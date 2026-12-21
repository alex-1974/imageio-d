/** Bounded, native RGB/RGBA implementation of the QOI 1.0 container. */
module imageio.formats.qoi.codec;

import imageio.core.selection : qoiEnabled;

static if (qoiEnabled)
{
    import imageio.format : ImageFormat, QoiColorSpace;
    import imageio.io : ImageReadError, ImageWriteError, ImageWriteOptions, ImageWriteResult,
        checkSourceRows, writeEncodedBuffer;
    import imageio.read : ImageReadCost, ImageReadLimits, ImageReadOutcome, ImageReadPath,
        ImageWindow, Operation, failed, selectWindow, windowFits;
    import imageio.region : AlphaInfo, AlphaSignal, ByteOrder, ImageRegion, ImageRegionInfo,
        MetadataState, PixelLayout, PixelStorage, SampleFormat, SampleNumericType,
        SamplePacking, SampleRepresentation, SourceModel, TransferFunction;
    import imageio.tiff_write : ImageEncodeRequest, QoiEncodeOptions;
    import transport : ByteSink;

    private alias E = ImageReadError;
    private enum format = ImageFormat.qoi;
    private enum headerSize = 14;
    private enum maxRun = 62;
    private enum ubyte rgbTag = 0xfe, rgbaTag = 0xff;
    private immutable ubyte[8] endMarker = [0, 0, 0, 0, 0, 0, 0, 1];

    private struct Pixel
    {
        ubyte r, g, b, a;

        size_t index() const @safe pure nothrow @nogc
        {
            return (r * 3 + g * 5 + b * 7 + a * 11) & 63;
        }
    }

    private uint read32(scope const(ubyte)[] bytes) @safe pure nothrow @nogc
    {
        return (cast(uint)bytes[0] << 24) | (cast(uint)bytes[1] << 16)
            | (cast(uint)bytes[2] << 8) | bytes[3];
    }

    private void put32(scope ubyte[] bytes, uint value) @safe pure nothrow @nogc
    {
        foreach (i; 0 .. 4)
            bytes[i] = cast(ubyte)(value >> (24 - 8 * i));
    }

    private struct Decoder
    {
        const(ubyte)[] chunks;
        size_t offset;
        size_t run;
        Pixel previous = Pixel(0, 0, 0, 255);
        Pixel[64] cache;

        E next(size_t remaining) @safe pure nothrow @nogc
        {
            if (run != 0)
            {
                --run;
                return E.none;
            }
            if (offset == chunks.length)
                return E.truncatedInput;
            const tag = chunks[offset++];
            if (tag == rgbTag || tag == rgbaTag)
            {
                const length = tag == rgbTag ? 3 : 4;
                if (chunks.length - offset < length)
                    return E.truncatedInput;
                previous.r = chunks[offset++];
                previous.g = chunks[offset++];
                previous.b = chunks[offset++];
                if (tag == rgbaTag)
                    previous.a = chunks[offset++];
            }
            else
            {
                switch (tag >> 6)
                {
                    case 0:
                        previous = cache[tag & 63];
                        break;
                    case 1:
                        previous.r = cast(ubyte)(previous.r + ((tag >> 4) & 3) - 2);
                        previous.g = cast(ubyte)(previous.g + ((tag >> 2) & 3) - 2);
                        previous.b = cast(ubyte)(previous.b + (tag & 3) - 2);
                        break;
                    case 2:
                        if (offset == chunks.length)
                            return E.truncatedInput;
                        const extra = chunks[offset++];
                        const green = (tag & 63) - 32;
                        previous.r = cast(ubyte)(previous.r + green + (extra >> 4) - 8);
                        previous.g = cast(ubyte)(previous.g + green);
                        previous.b = cast(ubyte)(previous.b + green + (extra & 15) - 8);
                        break;
                    default:
                        run = tag & 63;
                        if (run >= remaining)
                            return E.malformedInput;
                        break;
                }
            }
            cache[previous.index] = previous;
            return E.none;
        }
    }

    package(imageio) ImageReadOutcome readQoi(scope const(ubyte)[] input, Operation operation,
        ImageWindow requested, ImageReadLimits limits) @safe
    {
        if (input.length < headerSize + endMarker.length)
            return failed(E.truncatedInput, format);
        const width = read32(input[4 .. 8]);
        const height = read32(input[8 .. 12]);
        const components = input[12];
        const colorSpace = input[13];
        if (width == 0 || height == 0 || (components != 3 && components != 4)
            || colorSpace > QoiColorSpace.linear)
            return failed(E.malformedInput, format);
        if (input[$ - endMarker.length .. $] != endMarker[])
            return failed(E.malformedInput, format);

        const count = cast(ulong)width * height;
        const chunks = input[headerSize .. $ - endMarker.length];
        if ((count - 1) / maxRun >= chunks.length)
            return failed(E.truncatedInput, format);

        ImageReadOutcome result;
        auto info = ImageRegionInfo(width, height, components, SampleFormat.u8, PixelLayout.interleaved);
        info.sampleStrideBytes = components;
        info.sourceModel = SourceModel.rgb;
        info.colorMetadata.state = MetadataState.known;
        info.colorMetadata.model = SourceModel.rgb;
        info.colorMetadata.modelState = MetadataState.known;
        info.colorMetadata.transfer = colorSpace == QoiColorSpace.linear
            ? TransferFunction.linear : TransferFunction.sRGB;
        info.colorMetadata.transferState = MetadataState.known;
        info.representation.samples = SampleRepresentation(SampleNumericType.unsignedInteger,
            8, SamplePacking.byteAligned, ByteOrder.notApplicable, MetadataState.known);
        info.representation.palette = MetadataState.absent;
        info.representation.cfa = MetadataState.absent;
        info.representation.alpha = components == 4
            ? AlphaInfo(MetadataState.known, AlphaSignal.unassociated, 3)
            : AlphaInfo(MetadataState.absent);
        result.inspection.error = E.none;
        result.inspection.format = format;
        result.inspection.info = info;
        result.inspection.qoiColorSpace = cast(QoiColorSpace)colorSpace;
        if (operation == Operation.inspect)
            return result;

        const window = selectWindow(operation, requested, info);
        if (!windowFits(window, width, height))
            return failed(E.invalidRegion, format);
        if (count > limits.maximumPixels || count > size_t.max / components
            || window.width > limits.maximumOutputBytes / window.height / components)
            return failed(E.sizeLimit, format);

        const stride = window.width * components;
        auto output = new ubyte[stride * window.height];
        scope auto decoder = Decoder(chunks);
        auto remaining = cast(size_t)count;
        size_t position;
        foreach (y; 0 .. cast(size_t)height)
        {
            foreach (x; 0 .. cast(size_t)width)
            {
                const error = decoder.next(remaining--);
                if (error != E.none)
                    return failed(error, format);
                if (x >= window.x && x - window.x < window.width
                    && y >= window.y && y - window.y < window.height)
                {
                    output[position++] = decoder.previous.r;
                    output[position++] = decoder.previous.g;
                    output[position++] = decoder.previous.b;
                    if (components == 4)
                        output[position++] = decoder.previous.a;
                }
            }
        }
        if (decoder.offset != chunks.length)
            return failed(E.malformedInput, format);

        info.width = window.width;
        info.height = window.height;
        info.rowStrideBytes = stride;
        result.region = ImageRegion(info, window.x, window.y, output, null, PixelStorage.owned);
        result.cost = ImageReadCost(ImageReadPath.qoiScan, input.length, count * components,
            output.length, 0);
        return result;
    }

    // One encoded opcode plus its immediate bytes. Deltas wrap at the sample width.
    private size_t encodePixel(Pixel pixel, Pixel previous, ref Pixel[64] cache,
        scope ubyte[] chunk) @safe pure nothrow @nogc
    {
        const index = pixel.index;
        if (cache[index] == pixel)
        {
            chunk[0] = cast(ubyte)index;
            return 1;
        }
        cache[index] = pixel;

        if (pixel.a != previous.a)
        {
            chunk[0] = rgbaTag;
            chunk[1] = pixel.r;
            chunk[2] = pixel.g;
            chunk[3] = pixel.b;
            chunk[4] = pixel.a;
            return 5;
        }

        const red = cast(byte)(pixel.r - previous.r);
        const green = cast(byte)(pixel.g - previous.g);
        const blue = cast(byte)(pixel.b - previous.b);
        if (red >= -2 && red <= 1 && green >= -2 && green <= 1 && blue >= -2 && blue <= 1)
        {
            chunk[0] = cast(ubyte)(0x40 | ((red + 2) << 4) | ((green + 2) << 2) | (blue + 2));
            return 1;
        }

        const redGreen = red - green;
        const blueGreen = blue - green;
        if (green >= -32 && green <= 31 && redGreen >= -8 && redGreen <= 7
            && blueGreen >= -8 && blueGreen <= 7)
        {
            chunk[0] = cast(ubyte)(0x80 | (green + 32));
            chunk[1] = cast(ubyte)(((redGreen + 8) << 4) | (blueGreen + 8));
            return 2;
        }

        chunk[0] = rgbTag;
        chunk[1] = pixel.r;
        chunk[2] = pixel.g;
        chunk[3] = pixel.b;
        return 4;
    }

    private bool flushRun(scope ubyte[] output, ref size_t position, ref ubyte run)
    @safe pure nothrow @nogc
    {
        if (run == 0)
            return true;
        if (position == output.length)
            return false;
        output[position++] = cast(ubyte)(0xc0 | (run - 1));
        run = 0;
        return true;
    }

    package(imageio) ImageWriteResult writeQoi(ByteSink sink, ImageEncodeRequest request,
        scope const(ubyte)[] pixels, size_t stride, QoiEncodeOptions options,
        ImageWriteOptions limits) @safe
    {
        alias W = ImageWriteError;
        if (request.width == 0 || request.height == 0)
            return ImageWriteResult(W.invalidDimensions);
        const components = request.components;
        if (request.bitDepth != 8 || (components != 3 && components != 4)
            || options.colorSpace > QoiColorSpace.linear
            || (request.model != SourceModel.unknown && request.model != SourceModel.rgb))
            return ImageWriteResult(W.unsupportedRepresentation);

        const error = checkSourceRows(request.height, cast(ulong)request.width * components,
            pixels, stride);
        if (error != W.none)
            return ImageWriteResult(error);

        enum overhead = headerSize + endMarker.length;
        if (limits.maximumOutputBytes <= overhead)
            return ImageWriteResult(W.outputLimitExceeded);
        const count = cast(ulong)request.width * request.height;
        const payloadBudget = limits.maximumOutputBytes - overhead;
        if ((count - 1) / maxRun >= payloadBudget)
            return ImageWriteResult(W.outputLimitExceeded);
        const worstPerPixel = components + 1;
        const capacity = count > payloadBudget / worstPerPixel
            ? payloadBudget : cast(size_t)count * worstPerPixel;
        auto output = new ubyte[overhead + capacity];
        auto payload = output[headerSize .. headerSize + capacity];

        Pixel previous = Pixel(0, 0, 0, 255);
        Pixel[64] cache;
        ubyte run;
        size_t position;
        foreach (y; 0 .. cast(size_t)request.height)
        {
            const row = y * stride;
            foreach (x; 0 .. cast(size_t)request.width)
            {
                const offset = row + x * components;
                const pixel = Pixel(pixels[offset], pixels[offset + 1], pixels[offset + 2],
                    components == 4 ? pixels[offset + 3] : 255);
                if (pixel == previous)
                {
                    ++run;
                    if (run == maxRun && !flushRun(payload, position, run))
                        return ImageWriteResult(W.outputLimitExceeded);
                    continue;
                }

                if (!flushRun(payload, position, run))
                    return ImageWriteResult(W.outputLimitExceeded);
                ubyte[5] chunk;
                const length = encodePixel(pixel, previous, cache, chunk[]);
                if (length > payload.length - position)
                    return ImageWriteResult(W.outputLimitExceeded);
                payload[position .. position + length] = chunk[0 .. length];
                position += length;
                previous = pixel;
            }
        }
        if (!flushRun(payload, position, run))
            return ImageWriteResult(W.outputLimitExceeded);

        output[0 .. 4] = cast(const(ubyte)[])"qoif";
        put32(output[4 .. 8], request.width);
        put32(output[8 .. 12], request.height);
        output[12] = components;
        output[13] = cast(ubyte)options.colorSpace;
        const end = headerSize + position;
        output[end .. end + endMarker.length] = endMarker[];
        return writeEncodedBuffer(sink, output[0 .. end + endMarker.length]);
    }
}
