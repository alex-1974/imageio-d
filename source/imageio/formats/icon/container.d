/** ICO directories and ICNS elements with explicit entry selection. */
module imageio.formats.icon.container;

import imageio.core.selection : iconsEnabled, pngEnabled;

static if (iconsEnabled)
{
    import imageio.format : ImageFormat, pngSignature;
    import imageio.formats.icon.dib : IconDibLayout, inspectIconDib, decodeIconDib, planIconDib, encodeIconDib;
    import imageio.formats.packed_raster : little16, little32, putLittle16, putLittle32;
    import imageio.icon;
    import imageio.io : EncodedSink, ImageReadError, ImageWriteError, ImageWriteResult;
    import imageio.read : ImageReadLimits;
    import std.algorithm.sorting : sort;
    import transport : ByteSink;

    private alias E = ImageReadError;
    private alias W = ImageWriteError;
    private enum icoHeaderBytes = 6, icoEntryBytes = 16, icnsHeaderBytes = 8;

    private uint readBe32(scope const(ubyte)[] data, size_t offset) @safe pure nothrow @nogc
    {
        return (cast(uint)data[offset] << 24) | (cast(uint)data[offset + 1] << 16)
            | (cast(uint)data[offset + 2] << 8) | data[offset + 3];
    }

    private void putBe32(scope ubyte[] data, size_t offset, uint value) @safe pure nothrow @nogc
    {
        foreach (i; 0 .. 4)
            data[offset + i] = cast(ubyte)(value >> (24 - 8 * i));
    }

    /** ICNS modern types carry a square PNG or JPEG 2000 image. Scale
        distinguishes, for example, ic08 and ic13, both 256 pixels wide.
     */
    private struct IcnsType
    {
        uint code, width;
        ubyte scale;
    }

    private immutable pngTypes = [
        IcnsType(0x69637034, 16, 1),    // icp4
        IcnsType(0x69637035, 32, 1),    // icp5
        IcnsType(0x69637036, 64, 1),    // icp6
        IcnsType(0x69633037, 128, 1),   // ic07
        IcnsType(0x69633038, 256, 1),   // ic08
        IcnsType(0x69633039, 512, 1),   // ic09
        IcnsType(0x69633130, 1024, 2),  // ic10
        IcnsType(0x69633131, 32, 2),    // ic11
        IcnsType(0x69633132, 64, 2),    // ic12
        IcnsType(0x69633133, 256, 2),   // ic13
        IcnsType(0x69633134, 512, 2),   // ic14
    ];

    private uint legacySize(uint code) @safe pure nothrow @nogc
    {
        switch (code)
        {
            case 0x69733332, 0x73386d6b: return 16;   // is32, s8mk
            case 0x696c3332, 0x6c386d6b: return 32;   // il32, l8mk
            case 0x69683332, 0x68386d6b: return 48;   // ih32, h8mk
            case 0x69743332, 0x74386d6b: return 128;  // it32, t8mk
            default: return 0;
        }
    }

    private bool pngPrefix(scope const(ubyte)[] data) @safe pure nothrow @nogc
    {
        const length = data.length < pngSignature.length ? data.length : pngSignature.length;
        return length != 0 && data[0 .. length] == pngSignature[0 .. length];
    }

    private E checkIconPng(scope const(ubyte)[] data, IconRepresentation entry, size_t limit) @safe
    {
        if (!pngPrefix(data))
            return E.unsupportedRepresentation;

        static if (pngEnabled)
        {
            import imageio.formats.png.metadata : scanPng;
            import imageio.metadata : MetadataLimits;
            if (data.length > limit)
                return E.sizeLimit;
            const found = scanPng(data, null, MetadataLimits(limit), false, true);
            if (!found.metadata.complete)
                return found.metadata.error;
            if (found.png.width != entry.width || found.png.height != entry.height
                || (entry.bitsPerPixel != 0 && entry.bitsPerPixel != 32))
                return E.malformedInput;
            if (found.png.interlace != 0 || found.png.colorType != 6
                || found.png.representation.samples.bitDepth != 8 || found.png.hasAnimationChunks)
                return E.unsupportedRepresentation;
            return E.none;
        }
        else
            return E.unsupportedRepresentation;
    }

    private IconInspection scanIco(scope const(ubyte)[] encoded, IconReadLimits limits) @safe
    {
        enum format = ImageFormat.ico;
        if (encoded.length < icoHeaderBytes)
            return IconInspection(E.truncatedInput, format);
        const count = little16(encoded, 4);
        if (count == 0)
            return IconInspection(E.malformedInput, format);
        const endOfDirectory = icoHeaderBytes + count * icoEntryBytes;
        if (endOfDirectory > encoded.length)
            return IconInspection(E.truncatedInput, format);
        if (count > limits.maximumEntries
            || count > limits.image.maximumScratchBytes / IconRepresentation.sizeof)
            return IconInspection(E.sizeLimit, format);

        auto entries = new IconRepresentation[count];
        foreach (index, ref entry; entries)
        {
            const start = icoHeaderBytes + index * icoEntryBytes;
            const directory = encoded[start .. start + icoEntryBytes];
            const offset = little32(directory, 12);
            const length = little32(directory, 8);
            if (directory[3] != 0 || offset < endOfDirectory || length == 0)
                return IconInspection(E.malformedInput, format);
            if (offset > encoded.length || length > encoded.length - offset)
                return IconInspection(E.truncatedInput, format);

            entry.index = index;
            entry.width = directory[0] == 0 ? 256 : directory[0];
            entry.height = directory[1] == 0 ? 256 : directory[1];
            entry.bitsPerPixel = little16(directory, 6);
            entry.offset = offset;
            entry.length = length;
        }

        // Sorting only the metadata handles unsorted directories without
        // repeated scans or quadratic overlap checks.
        sort!((a, b) => a.offset < b.offset)(entries);
        size_t end = endOfDirectory;
        foreach (ref entry; entries)
        {
            if (entry.offset < end)
                return IconInspection(E.malformedInput, format);
            end = entry.offset + entry.length;
        }
        sort!((a, b) => a.index < b.index)(entries);

        foreach (ref entry; entries)
        {
            const start = icoHeaderBytes + entry.index * icoEntryBytes;
            const planes = little16(encoded, start + 4);
            if (planes > 1)
            {
                entry.error = E.malformedInput;
                continue;
            }

            const payload = encoded[entry.offset .. entry.offset + entry.length];
            const colorCount = encoded[start + 2];
            if (pngPrefix(payload))
            {
                entry.payload = IconPayload.png;
                entry.error = colorCount == 0
                    ? checkIconPng(payload, entry, limits.image.maximumEncodedBytes)
                    : E.malformedInput;
                if (entry.error == E.none)
                    entry.bitsPerPixel = 32;
            }
            else
            {
                IconDibLayout layout;
                entry.error = inspectIconDib(payload, entry, layout);
                if (entry.error == E.none && colorCount != 0 && colorCount != layout.colors)
                    entry.error = E.malformedInput;
            }
        }
        return IconInspection(E.none, format, entries);
    }

    private IconInspection scanIcns(scope const(ubyte)[] encoded, IconReadLimits limits) @safe
    {
        enum format = ImageFormat.icns;
        if (encoded.length < icnsHeaderBytes)
            return IconInspection(E.truncatedInput, format);

        const declared = readBe32(encoded, 4);
        if (declared > encoded.length)
            return IconInspection(E.truncatedInput, format);
        if (declared != encoded.length || declared == icnsHeaderBytes)
            return IconInspection(E.malformedInput, format);

        size_t count;
        for (size_t offset = icnsHeaderBytes; offset < encoded.length;)
        {
            if (encoded.length - offset < icnsHeaderBytes)
                return IconInspection(E.truncatedInput, format);
            const length = readBe32(encoded, offset + 4);
            if (length < icnsHeaderBytes)
                return IconInspection(E.malformedInput, format);
            if (length > encoded.length - offset)
                return IconInspection(E.truncatedInput, format);
            ++count;
            if (count > limits.maximumEntries
                || count > limits.image.maximumScratchBytes / IconRepresentation.sizeof)
                return IconInspection(E.sizeLimit, format);
            offset += length;
        }

        auto entries = new IconRepresentation[count];
        size_t offset = icnsHeaderBytes;
        foreach (index, ref entry; entries)
        {
            entry.index = index;
            entry.typeCode = readBe32(encoded, offset);
            entry.offset = offset + icnsHeaderBytes;
            entry.length = readBe32(encoded, offset + 4) - icnsHeaderBytes;
            offset = entry.offset + entry.length;

            foreach (ref type; pngTypes)
                if (type.code == entry.typeCode)
                {
                    entry.width = entry.height = type.width;
                    entry.scale = type.scale;
                    const payload = encoded[entry.offset .. offset];
                    if (pngPrefix(payload))
                    {
                        entry.payload = IconPayload.png;
                        entry.error = checkIconPng(payload, entry, limits.image.maximumEncodedBytes);
                        if (entry.error == E.none)
                            entry.bitsPerPixel = 32;
                    }
                    break;
                }
            if (entry.width == 0)
                entry.width = entry.height = legacySize(entry.typeCode);
        }
        return IconInspection(E.none, format, entries);
    }

    package(imageio) IconInspection scanIcon(ImageFormat format, scope const(ubyte)[] encoded,
        IconReadLimits limits) @safe
    {
        return format == ImageFormat.ico ? scanIco(encoded, limits) : scanIcns(encoded, limits);
    }

    package(imageio) IconRepresentationOutcome decodeIconEntry(IconRepresentation entry,
        scope const(ubyte)[] encoded, ImageReadLimits limits) @safe
    {
        if (entry.payload != IconPayload.png)
            return decodeIconDib(entry, encoded, limits);
        static if (pngEnabled)
        {
            import imageio.read : readImage;
            auto decoded = readImage(ImageFormat.png, encoded, limits);
            return IconRepresentationOutcome(decoded.error, entry, decoded.region, null, null, 0, decoded.cost);
        }
        else
            return IconRepresentationOutcome(E.unsupportedRepresentation, entry);
    }

    private struct WriteEntryPlan
    {
        size_t length;
        uint typeCode;
        IconDibLayout layout;
    }

    /** Validate every source and bound both total encoded bytes and
        one DIB staging buffer before the byte sink sees any data.
     */
    package(imageio) ImageWriteResult encodeIcon(ByteSink sink, ImageFormat format,
        scope const(IconWriteEntry)[] entries, IconWriteOptions options) @safe
    {
        const ico = format == ImageFormat.ico;
        if (entries.length == 0 || (ico && entries.length > ushort.max))
            return ImageWriteResult(W.invalidDimensions);
        if (!ico && entries.length > pngTypes.length)
            return ImageWriteResult(W.unsupportedRepresentation);
        const scratch = options.sharedOptions.maximumScratchBytes;
        if (entries.length > options.maximumEntries || entries.length > scratch / WriteEntryPlan.sizeof)
            return ImageWriteResult(W.outputLimitExceeded);

        auto plans = new WriteEntryPlan[entries.length];
        auto total = ico ? icoHeaderBytes + entries.length * icoEntryBytes : icnsHeaderBytes;
        const budget = options.sharedOptions.maximumOutputBytes < uint.max
            ? options.sharedOptions.maximumOutputBytes : uint.max;
        if (total > budget)
            return ImageWriteResult(W.outputLimitExceeded);

        size_t largestDib;
        uint usedTypes;
        foreach (index, ref entry; entries)
        {
            ref plan = plans[index];
            if (entry.width == 0 || entry.height == 0 || (ico && (entry.width > 256 || entry.height > 256)))
                return ImageWriteResult(W.invalidDimensions);
            if (ico && entry.scale != 1)
                return ImageWriteResult(W.unsupportedRepresentation);

            if (entry.payload == IconPayload.png)
            {
                if (entry.paletteRgb.length || entry.andMask.length || entry.rowStride || entry.useAlpha)
                    return ImageWriteResult(W.unsupportedRepresentation);
                if (!ico)
                {
                    if (entry.width != entry.height)
                        return ImageWriteResult(W.invalidDimensions);
                    foreach (i, ref type; pngTypes)
                        if (type.width == entry.width && type.scale == entry.scale)
                        {
                            const bit = 1U << i;
                            if ((usedTypes & bit) != 0)
                                return ImageWriteResult(W.unsupportedRepresentation);
                            usedTypes |= bit;
                            plan.typeCode = type.code;
                            break;
                        }
                    if (plan.typeCode == 0)
                        return ImageWriteResult(W.unsupportedRepresentation);
                }
                IconRepresentation expected;
                expected.width = entry.width;
                expected.height = entry.height;
                const error = checkIconPng(entry.bytes, expected, budget - total);
                if (error != E.none)
                {
                    switch (error)
                    {
                        case E.truncatedInput: return ImageWriteResult(W.truncatedInput);
                        case E.sizeLimit: return ImageWriteResult(W.outputLimitExceeded);
                        default: return ImageWriteResult(W.unsupportedRepresentation);
                    }
                }
                plan.length = entry.bytes.length;
            }
            else
            {
                if (!ico)
                    return ImageWriteResult(W.unsupportedRepresentation);
                const error = planIconDib(entry, plan.layout);
                if (error != W.none)
                    return ImageWriteResult(error);
                plan.length = plan.layout.length;
                if (plan.length > largestDib)
                    largestDib = plan.length;
            }

            const overhead = ico ? 0 : icnsHeaderBytes;
            if (overhead > budget - total || plan.length > budget - total - overhead)
                return ImageWriteResult(W.outputLimitExceeded);
            total += overhead + plan.length;
        }

        if (largestDib > scratch - entries.length * WriteEntryPlan.sizeof)
            return ImageWriteResult(W.outputLimitExceeded);
        auto staging = new ubyte[largestDib];
        auto output = EncodedSink(sink, budget);
        if (ico)
        {
            ubyte[icoHeaderBytes] header;
            putLittle16(header[], 2, 1);
            putLittle16(header[], 4, cast(ushort)entries.length);
            if (!output.put(header[]))
                return output.result;

            size_t offset = icoHeaderBytes + entries.length * icoEntryBytes;
            foreach (index, ref entry; entries)
            {
                const plan = plans[index];
                ubyte[icoEntryBytes] directory;
                directory[0] = cast(ubyte)entry.width;
                directory[1] = cast(ubyte)entry.height;
                directory[2] = cast(ubyte)plan.layout.colors;
                putLittle16(directory[], 4, 1);
                putLittle16(directory[], 6, entry.payload == IconPayload.png ? 32 : plan.layout.bits);
                putLittle32(directory[], 8, cast(uint)plan.length);
                putLittle32(directory[], 12, cast(uint)offset);
                if (!output.put(directory[]))
                    return output.result;
                offset += plan.length;
            }
        }
        else
        {
            ubyte[icnsHeaderBytes] header;
            header[0 .. 4] = cast(const(ubyte)[])"icns";
            putBe32(header[], 4, cast(uint)total);
            if (!output.put(header[]))
                return output.result;
        }

        foreach (index, ref entry; entries)
        {
            const plan = plans[index];
            if (!ico)
            {
                ubyte[icnsHeaderBytes] chunk;
                putBe32(chunk[], 0, plan.typeCode);
                putBe32(chunk[], 4, cast(uint)(icnsHeaderBytes + plan.length));
                if (!output.put(chunk[]))
                    return output.result;
            }
            if (entry.payload == IconPayload.png)
            {
                if (!output.put(entry.bytes))
                    return output.result;
            }
            else
            {
                auto pixels = staging[0 .. plan.length];
                encodeIconDib(entry, plan.layout, pixels);
                if (!output.put(pixels))
                    return output.result;
            }
        }
        return output.result;
    }
}
