/** Bounded technical metadata discovery and explicit payload transfer. */
module imageio.metadata;

import imageio.core.selection : tiffEnabled, pngEnabled, jpegEnabled;
import imageio.format : ImageFormat, isCodecDisabled;
import imageio.io : ImageReadError, ImageWriteError, MetadataDisposition;
import imageio.region : ImageRepresentation, MetadataState;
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
    if (isCodecDisabled(format))
        return MetadataInspection.init;
    if (encoded.length > limits.maximumInputBytes)
        return MetadataInspection(ImageReadError.sizeLimit);
    switch (format)
    {
        static if (pngEnabled)
        {
            case ImageFormat.png:
                import imageio.formats.png.metadata : scanPng;
                return scanPng(encoded, entries, limits, true).metadata;
        }
        static if (jpegEnabled)
        {
            case ImageFormat.jpeg:
                import imageio.formats.jpeg.metadata : scanJpeg;
                return scanJpeg(encoded, entries, limits);
        }
        static if (tiffEnabled)
        {
            case ImageFormat.tiff, ImageFormat.bigTiff:
                import imageio.formats.tiff.metadata : scanTiff;
                return scanTiff(format, encoded, entries, limits);
        }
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

package(imageio) ulong unsignedValue(scope const(ubyte)[] bytes, bool little = false)
@safe pure nothrow @nogc
{
    ulong result;
    foreach (i; 0 .. bytes.length)
        result = (result << 8) | bytes[little ? bytes.length - 1 - i : i];
    return result;
}

package(imageio) bool addRecord(scope MetadataEntry[] entries, ref size_t count, MetadataEntry entry)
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
    bool hasAnimationChunks; /// The resource carries APNG control or frame data.
}

/** Discover PNG sample packing, palette indices and alpha signalling without
    allocating pixel storage. Low-depth samples retain the PNG bit order.
 */
PngRepresentationResult inspectPngRepresentation(scope const(ubyte)[] encoded,
    MetadataLimits limits = MetadataLimits.init) @safe pure nothrow @nogc
{
    static if (pngEnabled)
    {
        import imageio.formats.png.metadata : scanPng;
        if (encoded.length > limits.maximumInputBytes)
            return PngRepresentationResult(E.sizeLimit);
        auto result = scanPng(encoded, null, limits, false);
        if (!result.metadata.complete)
            return PngRepresentationResult(result.metadata.error);
        return result.png;
    }
    else
        return PngRepresentationResult.init;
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
