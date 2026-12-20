module imageio.formats.jpeg.metadata;

import imageio.core.selection : jpegEnabled;

static if (jpegEnabled)
{
    import imageio.io : ImageReadError;
    import imageio.metadata : MetadataInspection, MetadataLimits, MetadataEntry, MetadataKind,
        unsignedValue, addRecord;
    import imageio.region : MetadataState;

    private alias K = MetadataKind;
    private alias E = ImageReadError;
    private alias S = MetadataState;

    import compression.jpeg : JpegLimits = Limits, MetadataSegment;
    import imageio.format : ImageFormat;
    import imageio.jpeg_io : inspectJpeg;
    import imageio.io : ImageWriteError, MetadataDisposition;
    import imageio.metadata : inspectImageMetadata, transferMetadata, MetadataTransferPolicy;

    package(imageio) MetadataInspection scanJpeg(scope const(ubyte)[] file, scope MetadataEntry[] entries,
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
}
