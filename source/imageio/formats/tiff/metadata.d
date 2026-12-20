module imageio.formats.tiff.metadata;

import imageio.core.selection : tiffEnabled;

static if (tiffEnabled)
{
    import imageio.io : ImageReadError;
    import imageio.metadata : MetadataInspection, MetadataLimits, MetadataEntry, MetadataKind,
        unsignedValue, addRecord;
    import imageio.region : MetadataState;

    private alias K = MetadataKind;
    private alias E = ImageReadError;
    private alias S = MetadataState;

    import imageio.format : ImageFormat;
    import imageio.metadata : inspectImageMetadata;

    package(imageio) MetadataInspection scanTiff(ImageFormat format, scope const(ubyte)[] file,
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
}
