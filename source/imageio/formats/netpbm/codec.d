/** Binary Netpbm PBM, PGM and PPM with native sample values. */
module imageio.formats.netpbm.codec;

import imageio.core.selection : netpbmEnabled;

static if (netpbmEnabled)
{
    import imageio.format : FormatVariant, ImageFormat;
    import imageio.io : ImageReadError, ImageWriteError, ImageWriteOptions, ImageWriteResult,
        checkSourceRows, writeEncodedBuffer;
    import imageio.read : ImageReadCost, ImageReadLimits, ImageReadOutcome, ImageReadPath,
        ImageWindow, NetpbmImageInfo, Operation, RasterStorageInfo, failed, selectWindow, windowFits;
    import imageio.region : AlphaInfo, ByteOrder, ImageRegion, ImageRegionInfo, MetadataState,
        PixelLayout, PixelStorage, SampleFormat, SampleNumericType, SamplePacking,
        SampleRepresentation, SourceModel;
    import imageio.tiff_write : ImageEncodeRequest, NetpbmEncodeOptions;
    import transport : ByteSink;

    private alias E = ImageReadError;
    private enum format = ImageFormat.netpbm;

    private bool space(ubyte c) @safe pure nothrow @nogc
    {
        return c == ' ' || (c >= '\t' && c <= '\r');
    }

    private void skipComment(scope const(ubyte)[] input, ref size_t offset)
    @safe pure nothrow @nogc
    {
        while (offset < input.length && input[offset] != '\r' && input[offset] != '\n')
            ++offset;
    }

    private E readNumber(scope const(ubyte)[] input, ref size_t offset, out uint value)
    @safe pure nothrow @nogc
    {
        if (offset == input.length)
            return E.truncatedInput;
        if (!space(input[offset]) && input[offset] != '#')
            return E.malformedInput;
        while (offset < input.length)
        {
            if (space(input[offset]))
                ++offset;
            else if (input[offset] == '#')
                skipComment(input, offset);
            else
                break;
        }
        if (offset == input.length)
            return E.truncatedInput;
        const start = offset;
        while (offset < input.length && input[offset] >= '0' && input[offset] <= '9')
        {
            const digit = input[offset] - '0';
            if (value > (uint.max - digit) / 10)
                return E.malformedInput;
            value = value * 10 + digit;
            ++offset;
        }
        return offset == start || value == 0 ? E.malformedInput : E.none;
    }

    private ulong rowBytes(size_t width, ubyte components, ubyte depth)
    @safe pure nothrow @nogc
    {
        return depth == 1 ? (cast(ulong)width + 7) / 8
            : cast(ulong)width * components * (depth / 8);
    }

    private bool samplesFit(scope const(ubyte)[] row, uint maxValue, ubyte depth)
    @safe pure nothrow @nogc
    {
        if (depth == 1 || maxValue == 255 || maxValue == 65535)
            return true;
        if (depth == 8)
        {
            foreach (value; row)
                if (value > maxValue)
                    return false;
        }
        else
        {
            for (size_t i; i < row.length; i += 2)
                if ((cast(uint)row[i] << 8 | row[i + 1]) > maxValue)
                    return false;
        }
        return true;
    }

    private void clearPadding(scope ubyte[] row, size_t width) @safe pure nothrow @nogc
    {
        const used = width % 8;
        if (used != 0)
            row[$ - 1] &= cast(ubyte)(0xff << (8 - used));
    }

    private void copyBitmapWindow(scope ubyte[] output, scope const(ubyte)[] source,
        size_t start, size_t width) @safe pure nothrow @nogc
    {
        if (start % 8 == 0)
        {
            const byteOffset = start / 8;
            output[] = source[byteOffset .. byteOffset + output.length];
            clearPadding(output, width);
            return;
        }

        foreach (x; 0 .. width)
        {
            const inputX = start + x;
            const bit = (source[inputX / 8] >> (7 - inputX % 8)) & 1;
            output[x / 8] |= cast(ubyte)(bit << (7 - x % 8));
        }
    }

    package(imageio) ImageReadOutcome readNetpbm(scope const(ubyte)[] input,
        Operation operation, ImageWindow requested, ImageReadLimits limits) @safe
    {
        const magic = input[1];
        if (magic < '4' || magic > '6')
            return failed(E.unsupportedRepresentation, format);

        size_t offset = 2;
        uint width, height, maxValue = 1;
        auto error = readNumber(input, offset, width);
        if (error == E.none)
            error = readNumber(input, offset, height);
        if (error == E.none && magic != '4')
            error = readNumber(input, offset, maxValue);
        if (error != E.none)
            return failed(error, format);
        if (maxValue > ushort.max)
            return failed(E.malformedInput, format);

        if (offset < input.length && input[offset] == '#')
            skipComment(input, offset);
        if (offset == input.length)
            return failed(E.truncatedInput, format);
        // Only one delimiter. The following byte may itself be whitespace or '#'.
        if (!space(input[offset]))
            return failed(E.malformedInput, format);
        ++offset;

        const ubyte depth = magic == '4' ? 1 : maxValue < 256 ? 8 : 16;
        const ubyte components = magic == '6' ? 3 : 1;
        const encodedStride = rowBytes(width, components, depth);
        const available = input.length - offset;
        if (height > available / encodedStride)
            return failed(E.truncatedInput, format);
        if (height * encodedStride != available)
            return failed(E.unsupportedRepresentation, format);

        ImageReadOutcome result;
        auto info = ImageRegionInfo(width, height, components, depth == 16 ? SampleFormat.u16
            : SampleFormat.u8, PixelLayout.interleaved);
        info.rowStrideBytes = cast(size_t)encodedStride;
        info.sampleStrideBytes = depth == 1 ? 0 : components * (depth / 8);
        info.sourceModel = components == 1 ? SourceModel.gray : SourceModel.rgb;
        info.representation.samples = SampleRepresentation(SampleNumericType.unsignedInteger,
            depth, depth == 1 ? SamplePacking.mostSignificantBitsFirst : SamplePacking.byteAligned,
            depth == 16 ? ByteOrder.bigEndian : ByteOrder.notApplicable, MetadataState.known);
        info.representation.palette = MetadataState.absent;
        info.representation.cfa = MetadataState.absent;
        info.representation.alpha = AlphaInfo(MetadataState.absent);
        result.inspection.format = format;
        result.inspection.error = E.none;
        result.inspection.info = info;
        result.inspection.rasterStorage = RasterStorageInfo(offset, encodedStride,
            cast(ubyte)(depth * components), true);
        const variant = magic == '4' ? FormatVariant.netpbmP4
            : magic == '5' ? FormatVariant.netpbmP5 : FormatVariant.netpbmP6;
        result.inspection.netpbm = NetpbmImageInfo(variant, cast(ushort)maxValue);
        if (operation == Operation.inspect)
            return result;

        const window = selectWindow(operation, requested, info);
        if (!windowFits(window, width, height))
            return failed(E.invalidRegion, format);
        const outputStride = rowBytes(window.width, components, depth);
        if (window.width > limits.maximumPixels / window.height
            || outputStride > limits.maximumOutputBytes / window.height)
            return failed(E.sizeLimit, format);

        const stride = cast(size_t)outputStride;
        auto output = new ubyte[stride * window.height];
        foreach (y; 0 .. window.height)
        {
            const source = offset + (y + window.y) * cast(size_t)encodedStride;
            auto row = output[y * stride .. (y + 1) * stride];
            if (depth == 1)
                copyBitmapWindow(row, input[source .. source + cast(size_t)encodedStride],
                    window.x, window.width);
            else
            {
                const start = source + window.x * info.sampleStrideBytes;
                const pixels = input[start .. start + stride];
                if (!samplesFit(pixels, maxValue, depth))
                    return failed(E.malformedInput, format);
                row[] = pixels;
            }
        }

        info.width = window.width;
        info.height = window.height;
        info.rowStrideBytes = stride;
        result.region = ImageRegion(info, window.x, window.y, output, null, PixelStorage.owned);
        result.cost = ImageReadCost(ImageReadPath.rasterRows, input.length,
            output.length, output.length, 0);
        return result;
    }

    package(imageio) ImageWriteResult writeNetpbm(ByteSink sink, ImageEncodeRequest request,
        scope const(ubyte)[] pixels, size_t stride, NetpbmEncodeOptions options,
        ImageWriteOptions limits) @safe
    {
        import std.format : formattedWrite;

        alias W = ImageWriteError;
        if (request.width == 0 || request.height == 0)
            return ImageWriteResult(W.invalidDimensions);
        const depth = request.bitDepth;
        const components = request.components;
        const model = components == 1 ? SourceModel.gray : SourceModel.rgb;
        if ((components != 1 && components != 3)
            || (depth == 1 && components != 1) || (depth != 1 && depth != 8 && depth != 16)
            || (depth == 16 && request.byteOrder != ByteOrder.bigEndian)
            || (request.model != SourceModel.unknown && request.model != model))
            return ImageWriteResult(W.unsupportedRepresentation);

        const storageMax = (1U << depth) - 1;
        const maxValue = options.maxValue == 0 ? storageMax : options.maxValue;
        if (maxValue > storageMax || (depth == 16 && maxValue < 256))
            return ImageWriteResult(W.unsupportedRepresentation);

        const magic = depth == 1 ? '4' : components == 1 ? '5' : '6';
        char[40] header;
        auto remaining = header[];
        formattedWrite(remaining, "P%c\n%u %u\n", magic, request.width, request.height);
        if (depth != 1)
            formattedWrite(remaining, "%u\n", maxValue);
        const headerSize = header.length - remaining.length;
        const encodedStride = rowBytes(request.width, components, depth);
        if (headerSize > limits.maximumOutputBytes
            || encodedStride > (limits.maximumOutputBytes - headerSize) / request.height)
            return ImageWriteResult(W.outputLimitExceeded);

        const error = checkSourceRows(request.height, encodedStride, pixels, stride);
        if (error != W.none)
            return ImageWriteResult(error);

        const rowSize = cast(size_t)encodedStride;
        auto output = new ubyte[headerSize + rowSize * request.height];
        output[0 .. headerSize] = cast(const(ubyte)[])header[0 .. headerSize];
        foreach (y; 0 .. cast(size_t)request.height)
        {
            const inputRow = pixels[y * stride .. y * stride + rowSize];
            if (!samplesFit(inputRow, maxValue, depth))
                return ImageWriteResult(W.unsupportedRepresentation);
            const start = headerSize + y * rowSize;
            auto outputRow = output[start .. start + rowSize];
            outputRow[] = inputRow;
            if (depth == 1)
                clearPadding(outputRow, request.width);
        }
        return writeEncodedBuffer(sink, output);
    }
}
