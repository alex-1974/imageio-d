module imageio.formats.png.metadata;

import imageio.core.selection : pngEnabled;

static if (pngEnabled)
{
    import imageio.io : ImageReadError;
    import imageio.metadata : MetadataInspection, MetadataLimits, MetadataEntry, MetadataKind,
        unsignedValue, addRecord;
    import imageio.region : MetadataState;

    private alias K = MetadataKind;
    private alias E = ImageReadError;
    private alias S = MetadataState;

    import compression.checksum : crc32;
    import imageio.format : pngSignature, ImageFormat;
    import imageio.metadata : PngRepresentationResult, inspectImageMetadata, inspectPngRepresentation,
        transferMetadata, MetadataTransferPolicy;
    import imageio.io : ImageWriteError, MetadataDisposition;
    import imageio.region : AlphaInfo, AlphaSignal, ByteOrder, ImageRepresentation,
        SampleNumericType, SamplePacking, SampleRepresentation;

    package(imageio) struct PngScan
    {
        MetadataInspection metadata;
        PngRepresentationResult png;
    }

    private PngScan pngError(E error) @safe pure nothrow @nogc
    {
        return PngScan(MetadataInspection(error));
    }

    package(imageio) PngScan scanPng(scope const(ubyte)[] file, scope MetadataEntry[] entries,
        MetadataLimits limits, bool collect, bool validateIdat = false) @safe pure nothrow @nogc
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
            if ((code != 0x49444154 || validateIdat)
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
                case 0x6163544c, 0x6663544c, 0x66644154: // acTL, fcTL, fdAT
                    png.hasAnimationChunks = true;
                    state = S.unsupported;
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
}
