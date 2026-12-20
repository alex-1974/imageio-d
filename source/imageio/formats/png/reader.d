module imageio.formats.png.reader;

import imageio.core.selection : pngEnabled;

static if (pngEnabled)
{
    import imageio.format : ImageFormat;
    import imageio.io : ImageReadError;
    import imageio.read : ImageReadLimits, ImageReadOutcome, ImageInspection, ImageWindow,
        ImageReadCost, ImageReadPath, Operation, failed, windowFits, selectWindow;
    import imageio.region : ImageRegion, ImageRegionInfo, PixelLayout, PixelStorage, SampleFormat;

    private alias F = ImageFormat;
    private alias E = ImageReadError;

    import compression.deflate : InflateWorkspace;
    import imageio.metadata : MetadataLimits, inspectPngRepresentation;
    import imageio.png_read : readPng;
    import imageio.tiff : TiffImageInfo;

    package(imageio) ImageReadOutcome readPngImage(scope const(ubyte)[] encoded, Operation operation,
        ImageWindow window, ImageReadLimits limits) @safe
    {
        const png = inspectPngRepresentation(encoded, MetadataLimits(limits.maximumEncodedBytes));
        if (png.error != E.none)
            return failed(png.error, F.png);

        const componentCounts = [1, 0, 3, 1, 2, 0, 4];
        const components = componentCounts[png.colorType];
        const bits = png.representation.samples.bitDepth;
        const pixelBits = bits * components;
        auto info = ImageRegionInfo(png.width, png.height, components,
            bits == 16 ? SampleFormat.u16 : SampleFormat.u8, PixelLayout.interleaved);
        info.representation = png.representation;
        auto result = ImageReadOutcome(ImageInspection(E.none, F.png, info, TiffImageInfo.init,
            png.colorType));
        if (png.interlace != 0)
            result.inspection.error = E.unsupportedRepresentation;
        if (operation == Operation.inspect || !result.complete)
            return result;

        window = selectWindow(operation, window, info);
        if (!windowFits(window, info.width, info.height))
        {
            result.inspection.error = E.invalidRegion;
            return result;
        }

        const fullRow = (cast(ulong)info.width * pixelBits + 7) / 8;
        const row = (cast(ulong)window.width * pixelBits + 7) / 8;
        if (info.width > limits.maximumPixels / info.height
            || row > limits.maximumOutputBytes / window.height
            || fullRow > size_t.max / info.height)
        {
            result.inspection.error = E.sizeLimit;
            return result;
        }
        const fullSize = cast(size_t)(fullRow * info.height);
        const crop = window.width != info.width || window.height != info.height;
        // The existing decoder stages IDAT, the filtered rows and a prior row.
        const extra = fullRow + info.height;
        const budget = limits.maximumScratchBytes;
        if (encoded.length > budget || extra > budget - encoded.length
            || fullSize > (budget - encoded.length - extra) / (crop ? 2 : 1))
        {
            result.inspection.error = E.sizeLimit;
            return result;
        }

        auto pixels = new ubyte[](fullSize);
        InflateWorkspace workspace;
        auto decoded = readPng(encoded, pixels[], cast(size_t)fullRow, workspace, limits.maximumPixels);
        result.inspection.error = decoded.error;
        if (!decoded.complete)
            return result;

        const rowStride = cast(size_t)row;
        if (crop)
            pixels = cropPng(pixels, cast(size_t)fullRow, window, rowStride, cast(uint)pixelBits);
        info.width = window.width;
        info.height = window.height;
        info.rowStrideBytes = rowStride;
        info.sampleStrideBytes = pixelBits / 8;
        result.region = ImageRegion(info, window.x, window.y, pixels, null, PixelStorage.owned);
        result.cost = ImageReadCost(ImageReadPath.fullImageDecode, encoded.length, fullSize,
            pixels.length);
        return result;
    }

    private ubyte[] cropPng(scope const(ubyte)[] full, size_t fullRow, ImageWindow window,
        size_t rowStride, uint pixelBits) @safe
    {
        auto output = new ubyte[](rowStride * window.height);
        foreach (y; 0 .. window.height)
        {
            const input = full[(y + window.y) * fullRow .. (y + window.y + 1) * fullRow];
            auto row = output[y * rowStride .. (y + 1) * rowStride];
            if (pixelBits >= 8)
            {
                const start = window.x * (pixelBits / 8);
                row[] = input[start .. start + rowStride];
            }
            else
            {
                const groups = 8 / pixelBits;
                const mask = (1U << pixelBits) - 1;
                foreach (x; 0 .. window.width)
                {
                    const inputX = window.x + x;
                    const shift = (groups - 1 - inputX % groups) * pixelBits;
                    const sample = (input[inputX / groups] >> shift) & mask;
                    row[x / groups] |= cast(ubyte)(sample << ((groups - 1 - x % groups) * pixelBits));
                }
            }
        }
        return output;
    }
}
