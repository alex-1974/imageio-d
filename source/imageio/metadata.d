/** Bounded technical metadata discovery and explicit payload transfer. */
module imageio.metadata;

import compression.checksum : crc32;
import compression.jpeg : JpegLimits = Limits, MetadataSegment;
import imageio.format : ImageFormat, pngSignature;
import imageio.io : ImageReadError, ImageWriteError, MetadataDisposition;
import imageio.jpeg_io : inspectJpeg;
import imageio.region : AlphaInfo, AlphaSignal, ByteOrder, ImageRepresentation,
    MetadataState, SampleNumericType, SamplePacking, SampleRepresentation;
import std.array : overlap;

/// Technical field identified by an encoded envelope.
enum MetadataKind : ubyte
{
    unknown, exif, iptc, xmp, icc, text, palette, transparency, colorSignal,
    tiffTag, geoKeyDirectory, geoAffine, noData, cfa
}

/** A payload location in the original encoded input, with no retained borrow.
    The identifier is a JPEG marker, PNG four-character chunk code (big endian),
    or TIFF tag number. A known record has a validated envelope and byte range,
    not necessarily valid or interpreted contents. Unsupported records may have
    a range for inspection, but cannot be copied by the transfer operation.
    The initial value has no payload and unknown state.
 */
struct MetadataEntry
{
    MetadataKind kind;
    MetadataState state = MetadataState.unknown;
    uint identifier;
    size_t offset;
    size_t length;
    bool fragment; /// One part of a larger declaration, such as a JPEG ICC profile.
}

/** Limits on inspected metadata without decoding samples.
    The byte cap applies to the complete input slice. The record cap also
    bounds the number of visited chunks, segments, or first-directory entries.
 */
struct MetadataLimits
{
    size_t maximumInputBytes = 64 * 1024 * 1024;
    size_t maximumRecords = 4096;
}

/** Result of examining an encoded metadata directory.
    Only the first count records in the caller's buffer are usable on success.
    On failure count is zero and buffer contents may be scratch. The initial
    result has unknown fields and incomplete discovery.
 */
struct MetadataInspection
{
    ImageReadError error = ImageReadError.unsupportedFormat;
    size_t count;

    /// Whether the declared inspection boundary was traversed successfully.
    @property bool complete() const @safe pure nothrow @nogc
    {
        return error == ImageReadError.none;
    }

    /** Query a field in the entries returned by this inspection.
        Absence only applies within the format's documented scan boundary.
        Multiple singleton declarations are reported as conflicting.
     */
    MetadataState fieldState(scope const(MetadataEntry)[] entries, MetadataKind kind)
    const @safe pure nothrow @nogc
    {
        if (!complete || entries.length < count)
            return MetadataState.unknown;
        auto state = MetadataState.absent;
        bool seen;
        bool seenDeclaration;
        foreach (ref entry; entries[0 .. count])
        {
            if (entry.kind != kind)
                continue;
            if (entry.state == MetadataState.conflicting
                || (seenDeclaration && !entry.fragment && isSingleton(kind)))
                return MetadataState.conflicting;
            if (!seen || entry.state == MetadataState.unsupported)
                state = entry.state;
            seen = true;
            seenDeclaration = seenDeclaration || !entry.fragment;
        }
        return state;
    }
}

private bool isSingleton(MetadataKind kind) @safe pure nothrow @nogc
{
    return kind == MetadataKind.exif || kind == MetadataKind.iptc
        || kind == MetadataKind.xmp || kind == MetadataKind.icc || kind == MetadataKind.palette
        || kind == MetadataKind.transparency || kind == MetadataKind.geoKeyDirectory
        || kind == MetadataKind.noData;
}

/** Discover metadata in a caller-supplied encoded byte slice.
    PNG scans through IEND, JPEG through the first SOS, and TIFF/BigTIFF
    inspect the first IFD only. The JPEG ICC segments are reported in profile
    order, with their marker prefixes removed. PNG chunk bodies and TIFF tag
    values retain their original framing-specific byte representation.
    No TIFF pointer tags or embedded metadata directories are followed.

    Examples:
    ---
    MetadataEntry[32] entries;
    auto inventory = inspectImageMetadata(ImageFormat.jpeg, encoded, entries[]);
    auto icc = inventory.fieldState(entries[], MetadataKind.icc);
    ---
 */
MetadataInspection inspectImageMetadata(ImageFormat format, scope const(ubyte)[] encoded,
    scope MetadataEntry[] entries, MetadataLimits limits = MetadataLimits.init)
@safe pure nothrow @nogc
{
    if (encoded.length > limits.maximumInputBytes)
        return MetadataInspection(ImageReadError.sizeLimit);
    switch (format)
    {
        case ImageFormat.png:
            return scanPng(encoded, entries, limits, true).metadata;
        case ImageFormat.jpeg:
            return scanJpeg(encoded, entries, limits);
        case ImageFormat.tiff, ImageFormat.bigTiff:
            return scanTiff(format, encoded, entries, limits);
        default:
            return MetadataInspection.init;
    }
}

/// Requested action for a selection of metadata records.
enum MetadataTransferPolicy : ubyte { reject, copy, drop }

/** Outcome of transferring a selection of technical metadata payloads.
    Failure and drop leave the destination untouched. The initial result
    denotes a rejected transfer.
 */
struct MetadataTransferResult
{
    ImageWriteError error = ImageWriteError.metadataRejected;
    MetadataDisposition disposition;
    size_t bytesCopied;
}

/** Copy, drop or reject a selection of metadata records.
    Copy concatenates known payloads in the supplied order, for example ICC
    fragments from a JPEG inspection. The destination must be separate from
    the encoded input. Only the returned prefix of the destination is written.
    The resulting bytes belong to the caller. Copying is independent of sample
    fidelity and does not authorize embedding bytes in a different container.
    Use the format-specific writer to validate and encode supported fields.
 */
MetadataTransferResult transferMetadata(scope const(ubyte)[] encoded,
    scope const(MetadataEntry)[] selection, MetadataTransferPolicy policy,
    scope ubyte[] destination) @safe pure nothrow @nogc
{
    if (selection.length == 0)
        return MetadataTransferResult(ImageWriteError.none);
    if (policy == MetadataTransferPolicy.drop)
        return MetadataTransferResult(ImageWriteError.none, MetadataDisposition.discarded);
    if (policy != MetadataTransferPolicy.copy)
        return MetadataTransferResult.init;

    size_t size;
    foreach (ref entry; selection)
    {
        if (entry.state != MetadataState.known)
            return MetadataTransferResult.init;
        if (entry.offset > encoded.length || entry.length > encoded.length - entry.offset)
            return MetadataTransferResult(ImageWriteError.truncatedInput);
        if (entry.length > destination.length - size)
            return MetadataTransferResult(ImageWriteError.outputLimitExceeded);
        size += entry.length;
    }
    if (size != 0 && overlap(encoded, destination[0 .. size]).length != 0)
        return MetadataTransferResult.init;
    size_t written;
    foreach (ref entry; selection)
    {
        destination[written .. written + entry.length] =
            encoded[entry.offset .. entry.offset + entry.length];
        written += entry.length;
    }
    return MetadataTransferResult(ImageWriteError.none, MetadataDisposition.preserved, written);
}

private alias K = MetadataKind;
private alias E = ImageReadError;
private alias S = MetadataState;

private ulong unsignedValue(scope const(ubyte)[] bytes, bool little = false)
@safe pure nothrow @nogc
{
    ulong result;
    foreach (i; 0 .. bytes.length)
        result = (result << 8) | bytes[little ? bytes.length - 1 - i : i];
    return result;
}

private bool addRecord(scope MetadataEntry[] entries, ref size_t count, MetadataEntry entry)
@safe pure nothrow @nogc
{
    if (count == entries.length)
        return false;
    entries[count++] = entry;
    return true;
}

/** Header and transparency declarations for PNG sample buffers.
    Layout describes the caller-supplied destination expected by readPng.
    Validation covers the chunk envelope and included metadata.
    It does not inflate IDAT data or validate its pixel values.
 */
struct PngRepresentationResult
{
    ImageReadError error = ImageReadError.unsupportedFormat;
    uint width;
    uint height;
    ubyte colorType;
    ubyte interlace;
    ImageRepresentation representation;
}

/** Discover PNG sample packing, palette indices and alpha signalling without
    allocating pixel storage. Low-depth samples retain the PNG bit order.
 */
PngRepresentationResult inspectPngRepresentation(scope const(ubyte)[] encoded,
    MetadataLimits limits = MetadataLimits.init) @safe pure nothrow @nogc
{
    if (encoded.length > limits.maximumInputBytes)
        return PngRepresentationResult(E.sizeLimit);
    auto result = scanPng(encoded, null, limits, false);
    if (!result.metadata.complete)
        return PngRepresentationResult(result.metadata.error);
    return result.png;
}

private struct PngScan
{
    MetadataInspection metadata;
    PngRepresentationResult png;
}

private PngScan pngError(E error) @safe pure nothrow @nogc
{
    return PngScan(MetadataInspection(error));
}

private PngScan scanPng(scope const(ubyte)[] file, scope MetadataEntry[] entries,
    MetadataLimits limits, bool collect) @safe pure nothrow @nogc
{
    if (file.length < pngSignature.length)
        return pngError(E.truncatedInput);
    if (file[0 .. 8] != pngSignature[])
        return pngError(E.unsupportedFormat);

    size_t count;
    size_t visited;
    bool seenIdat;
    size_t paletteEntries;
    bool seenTransparency;
    PngRepresentationResult png;
    for (size_t p = 8; p < file.length;)
    {
        if (visited++ >= limits.maximumRecords)
            return pngError(E.sizeLimit);
        if (file.length - p < 12)
            return pngError(E.truncatedInput);
        const length = cast(size_t)unsignedValue(file[p .. p + 4]);
        if (length > file.length - p - 12)
            return pngError(E.truncatedInput);
        const end = p + 8 + length;
        const code = cast(uint)unsignedValue(file[p + 4 .. p + 8]);
        const data = file[p + 8 .. end];
        foreach (byteValue; file[p + 4 .. p + 8])
            if (!(byteValue >= 'A' && byteValue <= 'Z')
                && !(byteValue >= 'a' && byteValue <= 'z'))
                return pngError(E.malformedInput);
        if (p == 8 && code != 0x49484452) // IHDR
            return pngError(E.malformedInput);
        // Pixel data belongs to the decoder's integrity check.
        if (code != 0x49444154
            && crc32(file[p + 4 .. end]) != unsignedValue(file[end .. end + 4]))
            return pngError(E.checksumFailure);

        auto kind = K.unknown;
        auto state = S.known;
        switch (code)
        {
            case 0x49484452: // IHDR
                if (p != 8 || !pngHeader(data, png))
                    return pngError(E.malformedInput);
                break;
            case 0x49444154: // IDAT
                if (png.colorType == 3 && paletteEntries == 0)
                    return pngError(E.malformedInput);
                seenIdat = true;
                break;
            case 0x49454e44: // IEND
                if (length != 0 || !seenIdat || end + 4 != file.length)
                    return pngError(E.malformedInput);
                return PngScan(MetadataInspection(E.none, count), png);
            case 0x504c5445: // PLTE
                if (paletteEntries != 0 || seenIdat || length == 0 || length % 3 != 0 || length > 768)
                    return pngError(E.malformedInput);
                if (png.colorType == 3 && length / 3 > (1U << png.representation.samples.bitDepth))
                    return pngError(E.malformedInput);
                paletteEntries = length / 3;
                kind = K.palette;
                break;
            case 0x74524e53: // tRNS
                if (seenIdat || length == 0 || (png.colorType == 3 && paletteEntries == 0))
                    return pngError(E.malformedInput);
                kind = K.transparency;
                state = pngTransparency(png, length, paletteEntries, seenTransparency);
                seenTransparency = true;
                break;
            case 0x65584966: kind = K.exif; break; // eXIf
            case 0x69434350: kind = K.icc; break; // iCCP
            case 0x74455874, 0x7a545874, 0x69545874: // tEXt, zTXt, iTXt
                kind = pngTextKind(data, code);
                if (kind == K.unknown)
                    return pngError(E.malformedInput);
                break;
            case 0x67414d41, 0x6348524d, 0x73524742, 0x63494350: // gAMA, cHRM, sRGB, cICP
                kind = K.colorSignal;
                break;
            default:
                // Preserve the existence and location of opaque ancillary data;
                // do not assert copy safety for unknown chunk semantics.
                if ((file[p + 4] & 0x20) == 0)
                    return pngError(E.unsupportedRepresentation);
                state = S.unsupported;
                break;
        }

        const structural = code == 0x49484452 || code == 0x49444154;
        if (collect && !structural && !addRecord(entries, count,
            MetadataEntry(kind, state, code, p + 8, length)))
            return pngError(E.sizeLimit);
        p = end + 4;
    }
    return pngError(E.truncatedInput);
}

private bool pngHeader(scope const(ubyte)[] data, ref PngRepresentationResult png)
@safe pure nothrow @nogc
{
    if (data.length != 13 || data[10] != 0 || data[11] != 0 || data[12] > 1)
        return false;
    const width = cast(uint)unsignedValue(data[0 .. 4]);
    const height = cast(uint)unsignedValue(data[4 .. 8]);
    const depth = data[8];
    const type = data[9];
    const packed = depth == 1 || depth == 2 || depth == 4;
    const ordinary = depth == 8 || depth == 16;
    if (width == 0 || height == 0 || width > int.max || height > int.max
        || !((type == 0 && (ordinary || packed)) || (type == 3 && (depth == 8 || packed))
            || ((type == 2 || type == 4 || type == 6) && ordinary)))
        return false;
    auto samples = SampleRepresentation(SampleNumericType.unsignedInteger, depth,
        packed ? SamplePacking.mostSignificantBitsFirst : SamplePacking.byteAligned,
        depth == 16 ? ByteOrder.bigEndian : ByteOrder.notApplicable, S.known);
    auto alpha = type == 4 || type == 6
        ? AlphaInfo(S.known, AlphaSignal.unassociated, type == 4 ? 1 : 3)
        : AlphaInfo(S.absent);
    png = PngRepresentationResult(E.none, width, height, type, data[12],
        ImageRepresentation(samples, type == 3 ? S.known : S.absent, S.absent, alpha));
    return true;
}

private S pngTransparency(ref PngRepresentationResult png, size_t length,
    size_t paletteEntries, bool duplicate)
@safe pure nothrow @nogc
{
    if (duplicate || png.colorType == 4 || png.colorType == 6)
        png.representation.alpha = AlphaInfo(S.conflicting);
    else if (png.colorType == 3 && length <= paletteEntries)
        png.representation.alpha = AlphaInfo(S.known, AlphaSignal.paletteTable);
    else if ((png.colorType == 0 && length == 2) || (png.colorType == 2 && length == 6))
        png.representation.alpha = AlphaInfo(S.known, AlphaSignal.colorKey);
    else
        png.representation.alpha = AlphaInfo(S.unsupported);
    return png.representation.alpha.state;
}

private K pngTextKind(scope const(ubyte)[] data, uint code) @safe pure nothrow @nogc
{
    size_t separator;
    while (separator < data.length && separator < 80 && data[separator] != 0)
        ++separator;
    if (separator == 0 || separator > 79 || separator == data.length)
        return K.unknown;
    const keyword = data[0 .. separator];
    if (code == 0x7a545874 // zTXt
        && (data.length - separator < 3 || data[separator + 1] != 0))
        return K.unknown;
    if (code == 0x69545874) // iTXt
    {
        if (data.length - separator < 5
            || data[separator + 1] > 1 || data[separator + 2] != 0)
            return K.unknown;
        size_t separators;
        foreach (value; data[separator + 3 .. $])
            if (value == 0 && ++separators == 2)
                break;
        if (separators != 2)
            return K.unknown;
        if (keyword == cast(const(ubyte)[])"XML:com.adobe.xmp")
            return K.xmp;
    }
    if (keyword == cast(const(ubyte)[])"Raw profile type iptc")
        return K.iptc;
    return K.text;
}

private MetadataInspection scanJpeg(scope const(ubyte)[] file, scope MetadataEntry[] entries,
    MetadataLimits limits) @safe pure nothrow @nogc
{
    if (file.length < 2)
        return MetadataInspection(E.truncatedInput);
    if (file[0] != 0xff || file[1] != 0xd8)
        return MetadataInspection(E.unsupportedFormat);

    size_t count;
    size_t visited;
    size_t startOfScan;
    for (size_t p = 2; p < file.length;)
    {
        if (visited++ >= limits.maximumRecords)
            return MetadataInspection(E.sizeLimit);
        if (file[p++] != 0xff)
            return MetadataInspection(E.malformedInput);
        while (p < file.length && file[p] == 0xff)
            ++p;
        if (file.length - p < 3)
            return MetadataInspection(E.truncatedInput);
        const marker = file[p++];
        if (marker == 0 || marker == 1 || (marker >= 0xd0 && marker <= 0xd9))
            return MetadataInspection(E.malformedInput);
        const length = cast(size_t)unsignedValue(file[p .. p + 2]);
        if (length < 2 || length > file.length - p)
            return MetadataInspection(E.truncatedInput);
        const end = p + length;
        p += 2;
        if (marker == 0xda)
        {
            startOfScan = end;
            break;
        }

        if ((marker >= 0xe0 && marker <= 0xef) || marker == 0xfe)
        {
            const payload = file[p .. end];
            if (marker == 0xed && prefixed(payload, photoshopIdentifier))
            {
                const error = scanPhotoshop(file, p + photoshopIdentifier.length,
                    end, entries, count, visited, limits);
                if (error != E.none)
                    return MetadataInspection(error);
                p = end;
                continue;
            }

            auto kind = K.unknown;
            auto state = S.known;
            bool fragment;
            if (marker == 0xe2 && prefixed(payload, "ICC_PROFILE\0") && payload.length < 14)
                return MetadataInspection(E.truncatedInput);
            // EXIF and fragmented ICC are added from the existing validated scanner.
            if (!(marker == 0xe1 && prefixed(payload, "Exif\0\0"))
                && !(marker == 0xe2 && prefixed(payload, "ICC_PROFILE\0")))
            {
                if (marker == 0xe1 && (prefixed(payload, "http://ns.adobe.com/xap/1.0/\0")
                    || prefixed(payload, "http://ns.adobe.com/xmp/extension/\0")))
                {
                    kind = K.xmp;
                    // Extended fragments require reassembly. Preserve the envelope
                    // for inspection and report that transfer is unavailable.
                    fragment = prefixed(payload, "http://ns.adobe.com/xmp/extension/\0");
                    if (fragment)
                        state = S.unsupported;
                }
                else if ((marker == 0xe0 && prefixed(payload, "JFIF\0"))
                    || (marker == 0xee && prefixed(payload, "Adobe")))
                    kind = K.colorSignal;
                else if (marker == 0xfe)
                    kind = K.text;
                else
                    state = S.unsupported;

                if (!addRecord(entries, count,
                    MetadataEntry(kind, state, marker, p, end - p, fragment)))
                    return MetadataInspection(E.sizeLimit);
            }
        }
        p = end;
    }
    if (startOfScan == 0)
        return MetadataInspection(E.truncatedInput);
    MetadataSegment[255] icc;
    const jpeg = inspectJpeg(file[0 .. startOfScan], icc[],
        JpegLimits(limits.maximumInputBytes));
    if (!jpeg.complete)
        return MetadataInspection(jpeg.error);
    if (jpeg.exifLength != 0 && !addRecord(entries, count,
        MetadataEntry(K.exif, S.known, 0xe1, jpeg.exifOffset, jpeg.exifLength)))
        return MetadataInspection(E.sizeLimit);
    foreach (i; 0 .. jpeg.iccSegments)
        if (!addRecord(entries, count,
            MetadataEntry(K.icc, S.known, 0xe2, icc[i].offset, icc[i].length, true)))
            return MetadataInspection(E.sizeLimit);
    return MetadataInspection(E.none, count);
}

private enum photoshopIdentifier = "Photoshop 3.0\0";

private E scanPhotoshop(scope const(ubyte)[] file, size_t p, size_t end,
    scope MetadataEntry[] entries, ref size_t count, ref size_t visited,
    MetadataLimits limits) @safe pure nothrow @nogc
{
    while (p < end)
    {
        if (visited++ >= limits.maximumRecords)
            return E.sizeLimit;
        if (end - p < 7)
            return E.truncatedInput;
        if (file[p .. p + 4] != cast(const(ubyte)[])"8BIM")
        {
            // Other envelopes may be valid. Their contents are opaque here.
            return addRecord(entries, count,
                MetadataEntry(K.unknown, S.unsupported, 0xed, p, end - p))
                ? E.none : E.sizeLimit;
        }
        const identifier = cast(uint)unsignedValue(file[p + 4 .. p + 6]);
        const nameBytes = (cast(size_t)file[p + 6] + 2) & ~size_t(1);
        p += 6;
        if (end - p < nameBytes + 4)
            return E.truncatedInput;
        p += nameBytes;
        const length = cast(size_t)unsignedValue(file[p .. p + 4]);
        p += 4;
        if (length > end - p || (length == end - p && (length & 1) != 0))
            return E.truncatedInput;
        const iptc = identifier == 0x0404;
        if (!addRecord(entries, count, MetadataEntry(iptc ? K.iptc : K.unknown,
            iptc ? S.known : S.unsupported, identifier, p, length)))
            return E.sizeLimit;
        p += length + (length & 1);
    }
    return E.none;
}

private bool prefixed(scope const(ubyte)[] bytes, string marker)
@safe pure nothrow @nogc
{
    return bytes.length >= marker.length
        && bytes[0 .. marker.length] == cast(const(ubyte)[]) marker;
}

private MetadataInspection scanTiff(ImageFormat format, scope const(ubyte)[] file,
    scope MetadataEntry[] entries, MetadataLimits limits) @safe pure nothrow @nogc
{
    const big = format == ImageFormat.bigTiff;
    const headerSize = big ? 16 : 8;
    const offsetSize = big ? 8 : 4;
    const countSize = big ? 8 : 2;
    const entrySize = big ? 20 : 12;
    if (file.length < headerSize)
        return MetadataInspection(E.truncatedInput);
    if (file[0] != file[1] || (file[0] != 'I' && file[0] != 'M'))
        return MetadataInspection(E.unsupportedFormat);
    const little = file[0] == 'I';
    if (unsignedValue(file[2 .. 4], little) != (big ? 43 : 42))
        return MetadataInspection(E.unsupportedFormat);
    if (big && (unsignedValue(file[4 .. 6], little) != 8
        || unsignedValue(file[6 .. 8], little) != 0))
        return MetadataInspection(E.malformedInput);
    const offset = unsignedValue(file[headerSize - offsetSize .. headerSize], little);
    if (offset < headerSize)
        return MetadataInspection(E.malformedInput);
    if (offset > file.length || file.length - offset < countSize + offsetSize)
        return MetadataInspection(E.truncatedInput);
    const first = cast(size_t)offset + countSize;
    const entryCount = unsignedValue(file[cast(size_t)offset .. first], little);
    if (entryCount > limits.maximumRecords)
        return MetadataInspection(E.sizeLimit);
    if (entryCount > (file.length - first - offsetSize) / entrySize)
        return MetadataInspection(E.truncatedInput);

    size_t count;
    foreach (i; 0 .. cast(size_t)entryCount)
    {
        const p = first + i * entrySize;
        const tag = cast(uint)unsignedValue(file[p .. p + 2], little);
        const type = unsignedValue(file[p + 2 .. p + 4], little);
        const elements = unsignedValue(file[p + 4 .. p + entrySize - offsetSize], little);
        auto kind = K.tiffTag;
        auto state = S.known;
        switch (tag)
        {
            // Fields defining pixel decoding, handled by TIFF inspection.
            case 254, 255, 256, 257, 258, 259, 262, 266, 273, 277, 278, 279, 284,
                317, 322, 323, 324, 325, 339, 347:
                continue;
            case 700: kind = K.xmp; break;
            case 33723: kind = K.iptc; break;
            case 34675: kind = K.icc; break;
            case 33421, 33422:
                kind = K.cfa;
                state = S.unsupported;
                break;
            case 34735: kind = K.geoKeyDirectory; break;
            case 33550, 33922, 34264: kind = K.geoAffine; break;
            case 42113: kind = K.noData; break;
            case 320: kind = K.palette; break;
            case 338: kind = K.transparency; break;
            case 34665, 330, 34853, 40965:
                // Directory references are not transferable payloads.
                kind = tag == 34665 ? K.exif : K.tiffTag;
                if (!addRecord(entries, count, MetadataEntry(kind, S.unsupported, tag)))
                    return MetadataInspection(E.sizeLimit);
                continue;
            case 269, 270, 271, 272, 274, 282, 283, 296, 305, 306, 315, 33432:
                break;
            default:
                state = S.unsupported;
                break;
        }

        size_t elementSize;
        switch (type)
        {
            case 1, 2, 6, 7: elementSize = 1; break;
            case 3, 8: elementSize = 2; break;
            case 4, 9, 11: elementSize = 4; break;
            case 5, 10, 12: elementSize = 8; break;
            case 16, 17: elementSize = big ? 8 : 0; break;
            default: break;
        }
        const field = p + entrySize - offsetSize;
        if (elementSize == 0 || elements == 0)
        {
            if (!addRecord(entries, count, MetadataEntry(kind, S.unsupported, tag)))
                return MetadataInspection(E.sizeLimit);
            continue;
        }
        if (elements > file.length / elementSize)
            return MetadataInspection(E.truncatedInput);
        const length = cast(size_t)elements * elementSize;
        const payload = length <= offsetSize ? field
            : unsignedValue(file[field .. field + offsetSize], little);
        if (payload > file.length || length > file.length - payload)
            return MetadataInspection(E.truncatedInput);
        if (!addRecord(entries, count,
            MetadataEntry(kind, state, tag, cast(size_t)payload, length)))
            return MetadataInspection(E.sizeLimit);
    }
    return MetadataInspection(E.none, count);
}

@safe unittest
{
    import compression.deflate : InflateWorkspace;
    import imageio.io : ImageWriteOptions, MetadataPolicy;
    import imageio.png_read : readPng;
    import imageio.png_write : PngWriteInfo, writePng;
    import transport : MemorySink;

    ubyte[1] pixels = [0b0001_1011]; // Four indexed 2-bit samples.
    immutable ubyte[] palette = [0, 0, 0, 30, 30, 30, 60, 60, 60, 90, 90, 90];
    const keyword = cast(const(ubyte)[])"Comment";
    const value = cast(const(ubyte)[])"Exact";
    auto file = new MemorySink;
    assert(writePng(file, PngWriteInfo(4, 1, 2, 3, false, palette, keyword, value),
        pixels[], 1, ImageWriteOptions(MetadataPolicy.allowLoss)).complete);

    MetadataEntry[8] entries;
    auto inventory = inspectImageMetadata(ImageFormat.png, file.data, entries[]);
    assert(inventory.complete && inventory.count == 2);
    assert(inventory.fieldState(entries[], K.palette) == S.known);
    assert(inventory.fieldState(entries[], K.icc) == S.absent);
    assert(entries[1].kind == K.text);

    auto png = inspectPngRepresentation(file.data);
    assert(png.error == E.none && png.width == 4 && png.height == 1);
    assert(png.representation.palette == S.known && png.representation.alpha.state == S.absent);
    assert(png.representation.samples.bitDepth == 2);
    assert(png.representation.samples.packing == SamplePacking.mostSignificantBitsFirst);
    assert(png.representation.samples.byteOrder == ByteOrder.notApplicable);

    ubyte[16] payload = 255;
    assert(transferMetadata(file.data, entries[1 .. 2], MetadataTransferPolicy.reject, payload[])
        .error == ImageWriteError.metadataRejected);
    assert(transferMetadata(file.data, entries[1 .. 2], MetadataTransferPolicy.drop, payload[])
        .disposition == MetadataDisposition.discarded);
    assert(transferMetadata(file.data, entries[1 .. 2], MetadataTransferPolicy.copy, payload[0 .. 2])
        .error == ImageWriteError.outputLimitExceeded);
    assert(payload[0] == 255);
    auto transfer = transferMetadata(file.data, entries[1 .. 2], MetadataTransferPolicy.copy,
        payload[]);
    assert(transfer.disposition == MetadataDisposition.preserved);
    assert(payload[0 .. transfer.bytesCopied] == cast(const(ubyte)[])"Comment\0Exact");

    auto roundTrip = new MemorySink;
    assert(writePng(roundTrip, PngWriteInfo(4, 1, 2, 3, false, palette,
        payload[0 .. keyword.length], payload[keyword.length + 1 .. transfer.bytesCopied]),
        pixels[], 1, ImageWriteOptions(MetadataPolicy.allowLoss)).complete);
    MetadataEntry[8] roundTripEntries;
    assert(inspectImageMetadata(ImageFormat.png, roundTrip.data, roundTripEntries[]).complete);
    const copiedText = roundTripEntries[1];
    assert(roundTrip.data[copiedText.offset .. copiedText.offset + copiedText.length]
        == payload[0 .. transfer.bytesCopied]);

    ubyte[1] decoded;
    InflateWorkspace workspace;
    assert(readPng(roundTrip.data, decoded[], 1, workspace).complete);
    assert(decoded[] == pixels[]);

    auto invalid = file.data.dup;
    invalid[entries[1].offset] ^= 1;
    assert(inspectImageMetadata(ImageFormat.png, invalid, entries[]).error == E.checksumFailure);
    assert(inspectImageMetadata(ImageFormat.png, file.data[0 .. $ - 1], entries[]).error ==
        E.truncatedInput);
    assert(inspectImageMetadata(ImageFormat.png, file.data, entries[0 .. 1]).error == E.sizeLimit);
    const limited = inspectImageMetadata(ImageFormat.png, file.data, entries[],
        MetadataLimits(ulong.sizeof, 8));
    assert(limited.error == E.sizeLimit && limited.fieldState(entries[], K.text) == S.unknown);

    auto alphaFile = new MemorySink;
    ubyte[8] rgba16 = [0, 1, 0, 2, 0, 3, 0xff, 0xff];
    assert(writePng(alphaFile, PngWriteInfo(1, 1, 16, 6), rgba16[], rgba16.length).complete);
    auto alpha = inspectPngRepresentation(alphaFile.data);
    assert(alpha.representation.samples.byteOrder == ByteOrder.bigEndian);
    assert(alpha.representation.alpha == AlphaInfo(S.known, AlphaSignal.unassociated, 3));
}

@safe unittest
{
    import imageio.io : ImageWriteOptions, MetadataPolicy;
    import imageio.jpeg_io : JpegWriteInfo, JpegWriteMetadata, readJpeg, writeJpeg;
    import transport : MemorySink;

    ubyte[64] pixels;
    foreach (i; 0 .. pixels.length)
        pixels[i] = cast(ubyte)(i * 3);
    immutable ubyte[6] exif = ['E', 'x', 'i', 'f', 0, 0];
    ubyte[128] icc;
    icc[3] = 128;
    icc[36 .. 40] = ['a', 'c', 's', 'p'];

    auto encoded = new MemorySink;
    auto options = ImageWriteOptions(MetadataPolicy.allowLoss);
    assert(writeJpeg(encoded, JpegWriteInfo(8, 8, 1), pixels[], 8, 10,
        options: options, metadata: JpegWriteMetadata(exif[], icc[])).complete);

    // Insert controlled opaque records ahead of the first scan.
    const xmp = cast(const(ubyte)[])"http://ns.adobe.com/xap/1.0/\0<x/>";
    const ps = cast(const(ubyte)[]) photoshopIdentifier ~
        cast(const(ubyte)[])"8BIM\x04\x04\0\0\0\0\0\x03abc\0";
    auto file = encoded.data[0 .. 2] ~
        cast(const(ubyte)[])[0xff, 0xe1, 0, cast(ubyte)(xmp.length + 2)] ~ xmp ~
        cast(const(ubyte)[])[0xff, 0xed, 0, cast(ubyte)(ps.length + 2)] ~ ps ~
        cast(const(ubyte)[])[0xff, 0xeb, 0, 3, 42] ~ encoded.data[2 .. $];

    MetadataEntry[12] entries;
    auto catalog = inspectImageMetadata(ImageFormat.jpeg, file, entries[]);
    assert(catalog.complete);
    assert(catalog.fieldState(entries[], K.exif) == S.known);
    assert(catalog.fieldState(entries[], K.icc) == S.known);
    assert(catalog.fieldState(entries[], K.xmp) == S.known);
    assert(catalog.fieldState(entries[], K.iptc) == S.known);
    assert(catalog.fieldState(entries[], K.unknown) == S.unsupported);
    assert(file[entries[1].offset .. entries[1].offset + entries[1].length]
        == cast(const(ubyte)[])"abc");

    ubyte[128] copiedIcc;
    auto transfer = transferMetadata(file, entries[catalog.count - 1 .. catalog.count],
        MetadataTransferPolicy.copy, copiedIcc[]);
    assert(transfer.bytesCopied == icc.length && copiedIcc[] == icc[]);
    assert(transferMetadata(file, entries[2 .. 3], MetadataTransferPolicy.copy, copiedIcc[])
        .error == ImageWriteError.metadataRejected);

    ubyte[64] decoded;
    assert(readJpeg(encoded.data, decoded[], 8).complete);
    assert(decoded[] != pixels[]); // JPEG samples can be lossy even with exact metadata bytes.
    auto roundTrip = new MemorySink;
    assert(writeJpeg(roundTrip, JpegWriteInfo(8, 8, 1), decoded[], 8, 10,
        options: options, metadata: JpegWriteMetadata(exif[], copiedIcc[])).complete);
    auto roundTripCatalog = inspectImageMetadata(ImageFormat.jpeg, roundTrip.data, entries[]);
    assert(roundTripCatalog.complete);
    const profile = entries[roundTripCatalog.count - 1];
    assert(profile.kind == K.icc && profile.length == icc.length);
    assert(roundTrip.data[profile.offset .. profile.offset + profile.length] == icc[]);
}

@safe unittest
{
    import imageio.tiff_write : TiffWriteInfo, TiffWriteMetadata, writeClassicTiff;
    import imageio.tiff_big_write : writeBigTiff;
    import imageio.tiff : inspect;
    import transport : MemorySink, MemorySource;

    const pixel = [ubyte(27)];
    immutable ushort[4] geoKeys = [1, 1, 0, 0];
    foreach (format; [ImageFormat.tiff, ImageFormat.bigTiff])
    foreach (noData; ["0", "-9999", "-99999"])
    {
        const value = cast(const(ubyte)[]) noData;
        const metadata = TiffWriteMetadata(value, geoKeys[]);
        auto sink = new MemorySink;
        const info = TiffWriteInfo(1, 1, 1, 1);
        auto written = format == ImageFormat.tiff
            ? writeClassicTiff(sink, info, pixel[], 1, metadata: metadata)
            : writeBigTiff(sink, info, pixel[], 1, metadata: metadata);
        assert(written.complete);
        MetadataEntry[4] entries;
        auto found = inspectImageMetadata(format, sink.data, entries[]);
        assert(found.complete && found.count == 2);
        assert(found.fieldState(entries[], K.geoKeyDirectory) == S.known);
        assert(found.fieldState(entries[], K.noData) == S.known);
        assert(found.fieldState(entries[], K.exif) == S.absent);
        foreach (entry; entries[0 .. found.count])
        {
            const bytes = sink.data[entry.offset .. entry.offset + entry.length];
            if (entry.kind == K.geoKeyDirectory)
                assert(bytes == [ubyte(1), 0, 1, 0, 0, 0, 0, 0]);
            else
            {
                assert(bytes.length == value.length + 1 && bytes[0 .. $ - 1] == value);
                assert(bytes[$ - 1] == 0);
                auto inspected = inspect(new MemorySource(sink.data));
                assert(inspected.ok && inspected.info.noDataValue == bytes);
            }
        }
        assert(inspectImageMetadata(format, sink.data[0 .. 24], entries[]).error ==
            E.truncatedInput);
    }
}


@safe unittest
{
    // Reject overlapping writes and incomplete selection before touching any bytes.
    ubyte[6] input = [1, 2, 3, 4, 5, 6];
    ubyte[4] output = 0xff;
    MetadataEntry[2] records = [
        MetadataEntry(K.exif, S.known, 1, 0, 2),
        MetadataEntry(K.exif, S.known, 1, 5, 2)
    ];
    auto result = transferMetadata(input[], records[], MetadataTransferPolicy.copy, output[]);
    assert(result.error == ImageWriteError.truncatedInput);
    assert(output[] == [ubyte(0xff), 0xff, 0xff, 0xff]);
    result = transferMetadata(input[], records[0 .. 1], MetadataTransferPolicy.copy, input[2 .. 4]);
    assert(result.error == ImageWriteError.metadataRejected);
    assert(input[] == [ubyte(1), 2, 3, 4, 5, 6]);

    records[1].length = 1;
    auto inventory = MetadataInspection(E.none, 2);
    assert(inventory.fieldState(records[], K.exif) == S.conflicting);
}
