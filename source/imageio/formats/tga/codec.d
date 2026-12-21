/** Uncompressed Truevision TGA grayscale and true-colour images. */
module imageio.formats.tga.codec;

import imageio.core.selection : tgaEnabled;

static if (tgaEnabled)
{
    import imageio.format : ImageFormat;
    import imageio.formats.packed_raster : PackedRaster, little16, little32,
        pixelEnd, putLittle16, putLittle32, readPacked, storePixels;
    import imageio.io : ImageReadError, ImageWriteError, ImageWriteOptions, ImageWriteResult,
        checkSourceRows, writeEncodedBuffer;
    import imageio.read : ImageReadLimits, ImageReadOutcome, ImageWindow, Operation,
        RasterStorageInfo, failed;
    import imageio.region : AlphaSignal, MetadataState, SourceModel;
    import imageio.tiff_write : ImageEncodeRequest, TgaEncodeOptions;
    import transport : ByteSink;

    private enum headerBytes = 18;
    private enum footerBytes = 26;
    private enum extensionBytes = 495;
    private enum signature = "TRUEVISION-XFILE.\0";
    private enum grayImage = 3;
    private enum trueColorImage = 2;
    private enum alphaRetained = 2;
    private enum alphaStraight = 3;
    private enum alphaAssociated = 4;
    private enum topOrigin = 0x20;
    private enum rightOrigin = 0x10;

    package(imageio) ImageReadOutcome readTga(scope const(ubyte)[] encoded,
        Operation operation, ImageWindow window, ImageReadLimits limits) @safe
    {
        alias E = ImageReadError;
        enum format = ImageFormat.tga;
        if (encoded.length < headerBytes)
            return failed(E.truncatedInput, format);

        const width = little16(encoded, 12);
        const height = little16(encoded, 14);
        if (width == 0 || height == 0 || encoded[1] > 1)
            return failed(E.malformedInput, format);
        const kind = encoded[2];
        const bits = encoded[16];
        const descriptor = encoded[17];
        const attributes = descriptor & 0x0f;
        const gray = kind == grayImage;
        if (encoded[1] != 0 || (descriptor & 0xc0) != 0
            || !(gray ? bits == 8 && attributes == 0
                : kind == trueColorImage && (bits == 24 && attributes == 0
                    || bits == 32 && (attributes == 0 || attributes == 8))))
            return failed(E.unsupportedRepresentation, format);

        const offset = headerBytes + encoded[0];
        const ubyte components = gray ? 1 : attributes == 8 ? 4 : 3;
        auto raster = PackedRaster(width, height, components, RasterStorageInfo(offset,
            cast(ulong)width * (bits / 8), bits, (descriptor & topOrigin) != 0,
            (descriptor & rightOrigin) != 0));
        if (components == 4)
            raster.alpha.state = MetadataState.unknown;

        const end = pixelEnd(raster);
        if (end > encoded.length)
            return failed(E.truncatedInput, format);
        if (encoded.length >= headerBytes + footerBytes
            && encoded[$ - signature.length .. $] == cast(const(ubyte)[])signature)
        {
            const footer = encoded.length - footerBytes;
            if (end > footer)
                return failed(E.truncatedInput, format);
            const extension = little32(encoded, footer);
            const developerDirectory = little32(encoded, footer + 4);
            if (developerDirectory != 0
                && (developerDirectory < end || developerDirectory >= footer))
                return failed(E.malformedInput, format);
            if (extension != 0)
            {
                if (extension < end || extension >= footer || footer - extension < extensionBytes
                    || little16(encoded, extension) != extensionBytes)
                    return failed(E.malformedInput, format);
                const alphaType = encoded[cast(size_t)extension + extensionBytes - 1];
                if (alphaType > alphaAssociated || (alphaType >= alphaRetained && components != 4))
                    return failed(E.unsupportedRepresentation, format);
                if (alphaType < alphaRetained)
                {
                    if (components == 4)
                        raster.components = 3;
                    raster.alpha.state = MetadataState.absent;
                }
                else if (alphaType == alphaStraight || alphaType == alphaAssociated)
                {
                    raster.alpha.state = MetadataState.known;
                    raster.alpha.signal = alphaType == alphaStraight
                        ? AlphaSignal.unassociated : AlphaSignal.associated;
                    raster.alpha.component = 3;
                }
            }
        }
        return readPacked(format, raster, encoded, operation, window, limits);
    }

    package(imageio) ImageWriteResult writeTga(ByteSink sink, ImageEncodeRequest request,
        scope const(ubyte)[] pixels, size_t stride, TgaEncodeOptions options,
        ImageWriteOptions limits) @safe
    {
        alias E = ImageWriteError;
        if (request.width == 0 || request.height == 0 || request.width > ushort.max
            || request.height > ushort.max)
            return ImageWriteResult(E.invalidDimensions);

        const gray = request.components == 1;
        const alpha = request.components == 4;
        const model = gray ? SourceModel.gray : SourceModel.rgb;
        if (request.bitDepth != 8 || (!gray && !alpha && request.components != 3)
            || (request.model != SourceModel.unknown && request.model != model)
            || (gray && options.use32BitStorage))
            return ImageWriteResult(E.unsupportedRepresentation);

        const ubyte bits = alpha || options.use32BitStorage ? 32 : cast(ubyte)(request.components * 8);
        auto raster = PackedRaster(request.width, request.height, request.components,
            RasterStorageInfo(headerBytes, cast(ulong)request.width * (bits / 8), bits,
                !options.bottomUp, options.rightToLeft));
        const end = pixelEnd(raster);
        const fullSize = end + (alpha ? extensionBytes : 0) + footerBytes;
        if (fullSize > limits.maximumOutputBytes || (alpha && end > uint.max))
            return ImageWriteResult(E.outputLimitExceeded);

        const error = checkSourceRows(raster.height, cast(ulong)raster.width * raster.components, pixels, stride);
        if (error != E.none)
            return ImageWriteResult(error);

        auto output = new ubyte[cast(size_t)fullSize];
        output[2] = gray ? grayImage : trueColorImage;
        putLittle16(output, 12, cast(ushort)request.width);
        putLittle16(output, 14, cast(ushort)request.height);
        output[16] = bits;
        output[17] = cast(ubyte)((options.bottomUp ? 0 : topOrigin)
            | (options.rightToLeft ? rightOrigin : 0) | (alpha ? 8 : 0));
        storePixels(raster, output, pixels, stride);

        const footer = output.length - footerBytes;
        if (alpha)
        {
            putLittle16(output, cast(size_t)end, extensionBytes);
            output[footer - 1] = alphaStraight;
            putLittle32(output, footer, cast(uint)end);
        }
        output[$ - signature.length .. $] = cast(const(ubyte)[])signature;
        return writeEncodedBuffer(sink, output);
    }
}
