/** Uncompressed Windows BITMAPINFOHEADER BMP files and packed DIBs. */
module imageio.formats.bmp.codec;

import imageio.core.selection : bmpEnabled;

static if (bmpEnabled)
{
    import imageio.format : ImageFormat;
    import imageio.formats.packed_raster : PackedRaster, little16, little32,
        pixelEnd, putLittle16, putLittle32, readPacked, storePixels;
    import imageio.io : ImageReadError, ImageWriteError, ImageWriteOptions, ImageWriteResult,
        checkSourceRows, writeEncodedBuffer;
    import imageio.read : ImageReadLimits, ImageReadOutcome, ImageWindow, Operation,
        RasterStorageInfo, failed;
    import imageio.region : SourceModel;
    import imageio.tiff_write : BmpEncodeOptions, ImageEncodeRequest;
    import transport : ByteSink;

    private enum fileHeaderBytes = 14;
    private enum infoHeaderBytes = 40;

    private ulong alignedStride(uint width, ushort bits) @safe pure nothrow @nogc
    {
        return (cast(ulong)width * (bits / 8) + 3) & ~3UL;
    }

    package(imageio) ImageReadOutcome readBmp(ImageFormat format, scope const(ubyte)[] encoded,
        Operation operation, ImageWindow window, ImageReadLimits limits) @safe
    {
        alias E = ImageReadError;
        const hasFileHeader = format == ImageFormat.bmp;
        const header = hasFileHeader ? fileHeaderBytes : 0;
        if (encoded.length < header + uint.sizeof)
            return failed(E.truncatedInput, format);
        if (little32(encoded, header) < 12)
            return failed(E.malformedInput, format);
        if (little32(encoded, header) != infoHeaderBytes)
            return failed(E.unsupportedRepresentation, format);
        if (encoded.length < header + infoHeaderBytes)
            return failed(E.truncatedInput, format);

        const width = cast(int)little32(encoded, header + 4);
        const height = cast(int)little32(encoded, header + 8);
        if (width <= 0 || height == 0 || height == int.min || little16(encoded, header + 12) != 1)
            return failed(E.malformedInput, format);
        const bits = little16(encoded, header + 14);
        if ((bits != 24 && bits != 32) || little32(encoded, header + 16) != 0
            || little32(encoded, header + 32) != 0)
            return failed(E.unsupportedRepresentation, format);

        const minimumOffset = header + infoHeaderBytes;
        const offset = hasFileHeader ? little32(encoded, 10) : minimumOffset;
        const declaredFileSize = hasFileHeader ? little32(encoded, 2) : 0;
        if (offset < minimumOffset || (hasFileHeader && little32(encoded, 6) != 0))
            return failed(E.malformedInput, format);

        auto raster = PackedRaster(cast(uint)width, cast(uint)(height < 0 ? -height : height), 3,
            RasterStorageInfo(offset, alignedStride(width, bits), cast(ubyte)bits, height < 0));
        const end = pixelEnd(raster);
        const declaredRasterSize = little32(encoded, header + 20);
        if ((declaredRasterSize != 0 && declaredRasterSize != end - offset)
            || (declaredFileSize != 0 && end > declaredFileSize))
            return failed(E.malformedInput, format);
        if (end > encoded.length || declaredFileSize > encoded.length)
            return failed(E.truncatedInput, format);

        return readPacked(format, raster, encoded, operation, window, limits);
    }

    package(imageio) ImageWriteResult writeBmp(ByteSink sink, ImageEncodeRequest request,
        scope const(ubyte)[] pixels, size_t stride, BmpEncodeOptions options,
        ImageWriteOptions limits) @safe
    {
        alias E = ImageWriteError;
        if (request.width == 0 || request.height == 0
            || request.width > int.max || request.height > int.max)
            return ImageWriteResult(E.invalidDimensions);
        if (request.bitDepth != 8 || request.components != 3
            || (request.model != SourceModel.rgb && request.model != SourceModel.unknown))
            return ImageWriteResult(E.unsupportedRepresentation);

        const hasFileHeader = request.format == ImageFormat.bmp;
        const header = hasFileHeader ? fileHeaderBytes : 0;
        const offset = header + infoHeaderBytes;
        const ubyte bits = options.use32BitStorage ? 32 : 24;
        auto raster = PackedRaster(request.width, request.height, 3,
            RasterStorageInfo(offset, alignedStride(request.width, bits), bits, options.topDown));
        const fullSize = pixelEnd(raster);
        if (fullSize > uint.max || fullSize > limits.maximumOutputBytes)
            return ImageWriteResult(E.outputLimitExceeded);

        const error = checkSourceRows(raster.height, cast(ulong)raster.width * raster.components, pixels, stride);
        if (error != E.none)
            return ImageWriteResult(error);

        auto output = new ubyte[cast(size_t)fullSize];
        if (hasFileHeader)
        {
            output[0 .. 2] = cast(const(ubyte)[])"BM";
            putLittle32(output, 2, cast(uint)fullSize);
            putLittle32(output, 10, offset);
        }
        putLittle32(output, header, infoHeaderBytes);
        putLittle32(output, header + 4, request.width);
        const height = cast(int)request.height;
        putLittle32(output, header + 8, cast(uint)(options.topDown ? -height : height));
        putLittle16(output, header + 12, 1);
        putLittle16(output, header + 14, bits);
        putLittle32(output, header + 20, cast(uint)(fullSize - offset));
        storePixels(raster, output, pixels, stride);
        return writeEncodedBuffer(sink, output);
    }
}
