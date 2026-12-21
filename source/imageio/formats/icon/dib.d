/** Windows icon DIBs have separate XOR and AND rows in one double-height DIB. */
module imageio.formats.icon.dib;

import imageio.core.selection : iconsEnabled;

static if (iconsEnabled)
{
    import imageio.format : ImageFormat;
    import imageio.formats.packed_raster : PackedRaster, alignedDibStride, little16, little32,
        putLittle16, putLittle32, readPacked, storePixels;
    import imageio.icon;
    import imageio.io : ImageReadError, ImageWriteError, checkSourceRows;
    import imageio.read : ImageReadCost, ImageReadLimits, ImageReadPath, ImageWindow,
        Operation, RasterStorageInfo;
    import imageio.region : AlphaInfo, AlphaSignal, ByteOrder, ImageRegion, ImageRegionInfo,
        MetadataState, PixelLayout, PixelStorage, SampleFormat, SampleNumericType, SamplePacking,
        SampleRepresentation;

    private alias E = ImageReadError;
    private alias W = ImageWriteError;
    private enum dibHeaderBytes = 40;

    package(imageio) struct IconDibLayout
    {
        ushort bits;
        size_t colors;
        size_t xorOffset, xorStride, andOffset, andStride, length;
    }

    // ICO directory dimensions have already been bounded to 256x256.
    private IconDibLayout makeLayout(uint width, uint height, ushort bits, size_t colors)
    @safe pure nothrow @nogc
    {
        const xorOffset = dibHeaderBytes + colors * 4;
        const xorStride = cast(size_t)alignedDibStride(width, bits);
        const andOffset = xorOffset + xorStride * height;
        const andStride = cast(size_t)alignedDibStride(width, 1);
        return IconDibLayout(bits, colors, xorOffset, xorStride, andOffset, andStride,
            andOffset + andStride * height);
    }

    private IconPayload dibPayload(ushort bits) @safe pure nothrow @nogc
    {
        switch (bits)
        {
            case 4: return IconPayload.dib4;
            case 8: return IconPayload.dib8;
            case 32: return IconPayload.dib32;
            default: return IconPayload.unsupported;
        }
    }

    package(imageio) E inspectIconDib(scope const(ubyte)[] data, ref IconRepresentation entry,
        out IconDibLayout layout) @safe pure nothrow @nogc
    {
        if (data.length < 4)
            return E.truncatedInput;
        if (little32(data, 0) != dibHeaderBytes)
            return E.unsupportedRepresentation;
        if (data.length < dibHeaderBytes)
            return E.truncatedInput;
        if (little32(data, 4) != entry.width || little32(data, 8) != entry.height * 2
            || little16(data, 12) != 1)
            return E.malformedInput;
        const bits = little16(data, 14);
        if (entry.bitsPerPixel != 0 && entry.bitsPerPixel != bits)
            return E.malformedInput;
        entry.bitsPerPixel = bits;
        entry.payload = dibPayload(bits);
        if (entry.payload == IconPayload.unsupported || little32(data, 16) != 0)
            return E.unsupportedRepresentation;

        uint colors = little32(data, 32);
        if (bits < 32)
        {
            const maximum = 1U << bits;
            if (colors > maximum)
                return E.malformedInput;
            if (colors == 0)
                colors = maximum;
        }
        else if (colors != 0)
            return E.unsupportedRepresentation;

        layout = makeLayout(entry.width, entry.height, bits, colors);
        const declaredImageSize = little32(data, 20);
        if (declaredImageSize != 0 && declaredImageSize != layout.andOffset - layout.xorOffset
            && declaredImageSize != layout.length - layout.xorOffset)
            return E.malformedInput;
        if (data.length < layout.length)
            return E.truncatedInput;
        if (data.length != layout.length)
            return E.unsupportedRepresentation;
        return E.none;
    }

    private bool indicesFit(scope const(ubyte)[] row, size_t width, ushort bits, size_t colors)
    @safe pure nothrow @nogc
    {
        if (bits == 4)
        {
            foreach (x; 0 .. width)
            {
                const index = x % 2 == 0 ? row[x / 2] >> 4 : row[x / 2] & 15;
                if (index >= colors)
                    return false;
            }
        }
        else
            foreach (index; row)
                if (index >= colors)
                    return false;
        return true;
    }

    private void clearPadding(scope ubyte[] row, size_t width, ushort bits) @safe pure nothrow @nogc
    {
        const usedBits = width * bits % 8;
        if (usedBits != 0)
            row[$ - 1] &= cast(ubyte)(0xff << (8 - usedBits));
    }

    package(imageio) IconRepresentationOutcome decodeIconDib(IconRepresentation entry,
        scope const(ubyte)[] data, ImageReadLimits limits) @safe
    {
        IconDibLayout layout;
        const error = inspectIconDib(data, entry, layout);
        if (error != E.none)
            return IconRepresentationOutcome(error, entry);
        if (cast(ulong)entry.width * entry.height > limits.maximumPixels)
            return IconRepresentationOutcome(E.sizeLimit, entry);

        bool hasAlpha;
        if (layout.bits == 32)
            for (size_t i = layout.xorOffset + 3; i < layout.andOffset; i += 4)
                if (data[i] != 0)
                {
                    hasAlpha = true;
                    break;
                }
        const pixelBits = layout.bits == 32 ? (hasAlpha ? 32 : 24) : layout.bits;
        const row = (entry.width * pixelBits + 7) / 8;
        const maskRow = (entry.width + 7) / 8;
        const bytes = cast(size_t)(row + maskRow) * entry.height + layout.colors * 3;
        if (bytes > limits.maximumOutputBytes)
            return IconRepresentationOutcome(E.sizeLimit, entry);

        ImageRegion region;
        if (layout.bits == 32)
        {
            auto raster = PackedRaster(entry.width, entry.height, hasAlpha ? 4 : 3,
                RasterStorageInfo(layout.xorOffset, layout.xorStride, 32, false));
            if (hasAlpha)
                raster.alpha = AlphaInfo(MetadataState.known, AlphaSignal.unassociated, 3);
            auto decoded = readPacked(ImageFormat.ico, raster, data, Operation.whole, ImageWindow.init, limits);
            if (!decoded.complete)
                return IconRepresentationOutcome(decoded.error, entry);
            region = decoded.region;
        }
        else
        {
            auto pixels = new ubyte[row * entry.height];
            foreach (y; 0 .. cast(size_t)entry.height)
            {
                const start = layout.xorOffset + (entry.height - 1 - y) * layout.xorStride;
                const input = data[start .. start + row];
                if (!indicesFit(input, entry.width, layout.bits, layout.colors))
                    return IconRepresentationOutcome(E.malformedInput, entry);
                auto output = pixels[y * row .. (y + 1) * row];
                output[] = input;
                clearPadding(output, entry.width, layout.bits);
            }
            auto info = ImageRegionInfo(entry.width, entry.height, 1, SampleFormat.u8,
                PixelLayout.interleaved, row, layout.bits == 8 ? 1 : 0);
            info.representation.samples = SampleRepresentation(SampleNumericType.unsignedInteger,
                layout.bits, layout.bits == 4 ? SamplePacking.mostSignificantBitsFirst
                : SamplePacking.byteAligned, ByteOrder.notApplicable, MetadataState.known);
            info.representation.palette = MetadataState.known;
            info.representation.alpha = AlphaInfo(MetadataState.absent);
            info.representation.cfa = MetadataState.absent;
            region = ImageRegion(info, 0, 0, pixels, null, PixelStorage.owned);
        }

        auto mask = new ubyte[maskRow * entry.height];
        foreach (y; 0 .. cast(size_t)entry.height)
        {
            const start = layout.andOffset + (entry.height - 1 - y) * layout.andStride;
            auto output = mask[y * maskRow .. (y + 1) * maskRow];
            output[] = data[start .. start + maskRow];
            clearPadding(output, entry.width, 1);
        }
        auto palette = new ubyte[layout.colors * 3];
        foreach (index; 0 .. layout.colors)
        {
            const start = dibHeaderBytes + index * 4;
            const output = index * 3;
            palette[output] = data[start + 2];
            palette[output + 1] = data[start + 1];
            palette[output + 2] = data[start];
        }
        return IconRepresentationOutcome(E.none, entry, region, palette, mask, maskRow,
            ImageReadCost(ImageReadPath.rasterRows, data.length, bytes, bytes));
    }

    package(imageio) W planIconDib(in IconWriteEntry entry, out IconDibLayout layout) @safe
    {
        ushort bits;
        switch (entry.payload)
        {
            case IconPayload.dib4: bits = 4; break;
            case IconPayload.dib8: bits = 8; break;
            case IconPayload.dib32: bits = 32; break;
            default: return W.unsupportedRepresentation;
        }
        const colors = entry.paletteRgb.length / 3;
        if (bits == 32)
        {
            if (entry.paletteRgb.length != 0)
                return W.unsupportedRepresentation;
        }
        else if (entry.useAlpha || colors == 0 || colors > (1U << bits)
            || entry.paletteRgb.length % 3 != 0)
            return W.unsupportedRepresentation;

        const maskBytes = ((entry.width + 7) / 8) * entry.height;
        if (entry.andMask.length < maskBytes)
            return W.truncatedInput;
        if (entry.andMask.length != maskBytes)
            return W.unsupportedRepresentation;
        const pixelBits = bits == 32 && !entry.useAlpha ? 24 : bits;
        const row = (entry.width * pixelBits + 7) / 8;
        const error = checkSourceRows(entry.height, row, entry.bytes, entry.rowStride);
        if (error != W.none)
            return error;

        bool hasAlpha;
        foreach (y; 0 .. cast(size_t)entry.height)
        {
            const input = entry.bytes[y * entry.rowStride .. y * entry.rowStride + row];
            if (bits < 32 && !indicesFit(input, entry.width, bits, colors))
                return W.unsupportedRepresentation;
            if (entry.useAlpha && !hasAlpha)
                for (size_t i = 3; i < input.length; i += 4)
                    if (input[i] != 0)
                    {
                        hasAlpha = true;
                        break;
                    }
        }
        if (entry.useAlpha && !hasAlpha)
            return W.unsupportedRepresentation;

        layout = makeLayout(entry.width, entry.height, bits, colors);
        return W.none;
    }

    package(imageio) void encodeIconDib(in IconWriteEntry entry, IconDibLayout layout,
        scope ubyte[] output) @safe
    {
        output[] = 0;
        putLittle32(output, 0, dibHeaderBytes);
        putLittle32(output, 4, entry.width);
        putLittle32(output, 8, entry.height * 2);
        putLittle16(output, 12, 1);
        putLittle16(output, 14, layout.bits);
        putLittle32(output, 20, cast(uint)(layout.andOffset - layout.xorOffset));
        putLittle32(output, 32, cast(uint)layout.colors);
        foreach (index; 0 .. layout.colors)
        {
            const start = dibHeaderBytes + index * 4;
            const source = index * 3;
            output[start] = entry.paletteRgb[source + 2];
            output[start + 1] = entry.paletteRgb[source + 1];
            output[start + 2] = entry.paletteRgb[source];
        }
        if (layout.bits == 32)
        {
            const raster = PackedRaster(entry.width, entry.height, entry.useAlpha ? 4 : 3,
                RasterStorageInfo(layout.xorOffset, layout.xorStride, 32, false));
            storePixels(raster, output, entry.bytes, entry.rowStride);
        }
        else
        {
            const row = (entry.width * layout.bits + 7) / 8;
            foreach (y; 0 .. cast(size_t)entry.height)
            {
                const start = layout.xorOffset + (entry.height - 1 - y) * layout.xorStride;
                auto stored = output[start .. start + row];
                stored[] = entry.bytes[y * entry.rowStride .. y * entry.rowStride + row];
                clearPadding(stored, entry.width, layout.bits);
            }
        }

        const maskRow = (entry.width + 7) / 8;
        foreach (y; 0 .. cast(size_t)entry.height)
        {
            const start = layout.andOffset + (entry.height - 1 - y) * layout.andStride;
            auto stored = output[start .. start + maskRow];
            stored[] = entry.andMask[y * maskRow .. (y + 1) * maskRow];
            clearPadding(stored, entry.width, 1);
        }
    }
}
