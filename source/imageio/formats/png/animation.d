/** Bounded APNG frame scan and streaming writer over the native PNG/zlib layer. */
module imageio.formats.png.animation;

import imageio.core.selection : pngEnabled;

static if (pngEnabled)
{
    import compression.checksum : Crc32, crc32;
    import compression.core : DecodeLimits, DecodeStatus, ErrorCode;
    import compression.deflate : InflateWorkspace;
    import compression.encode : encodeZlibStored;
    import compression.zlib : inflateZlib;
    import imageio.animation;
    import imageio.format : ImageFormat, pngSignature;
    import imageio.io : ImageReadError, ImageWriteError, ImageWriteResult,
        checkSourceRows, writeEncodedBuffer;
    import imageio.png_read : unfilterRow;
    import imageio.read : ImageReadCost, ImageReadPath, ImageWindow, windowFits;
    import imageio.region : AlphaInfo, AlphaSignal, ByteOrder, ImageRegion, ImageRegionInfo,
        MetadataState, PixelLayout, PixelStorage, SampleFormat, SampleNumericType, SamplePacking,
        SampleRepresentation, SourceModel;
    import transport : ByteSink;

    private alias E = ImageReadError;
    private alias W = ImageWriteError;
    private enum format = ImageFormat.png;
    private enum uint ihdr = 0x49484452, actl = 0x6163544c, fctl = 0x6663544c,
        idat = 0x49444154, fdat = 0x66644154, plte = 0x504c5445, trns = 0x74524e53,
        iend = 0x49454e44;

    package(imageio) struct ApngFrameRange
    {
        size_t start, end, bytes;
        bool usesIdat;
    }

    private uint read32(scope const(ubyte)[] data, size_t offset) @safe pure nothrow @nogc
    {
        return (cast(uint)data[offset] << 24) | (cast(uint)data[offset + 1] << 16)
            | (cast(uint)data[offset + 2] << 8) | data[offset + 3];
    }

    private ushort read16(scope const(ubyte)[] data, size_t offset) @safe pure nothrow @nogc
    {
        return cast(ushort)((data[offset] << 8) | data[offset + 1]);
    }

    private void put32(scope ubyte[] data, size_t offset, uint value) @safe pure nothrow @nogc
    {
        foreach (i; 0 .. 4)
            data[offset + i] = cast(ubyte)(value >> (24 - 8 * i));
    }

    private void put16(scope ubyte[] data, size_t offset, ushort value) @safe pure nothrow @nogc
    {
        data[offset] = cast(ubyte)(value >> 8);
        data[offset + 1] = cast(ubyte)value;
    }

    private bool readControl(scope const(ubyte)[] data, ref AnimationFrameControl frame,
        uint width, uint height, bool usesIdat) @safe pure nothrow @nogc
    {
        const rect = ImageWindow(read32(data, 12), read32(data, 16), read32(data, 4), read32(data, 8));
        if (!windowFits(rect, width, height) || data[24] > 2 || data[25] > 1)
            return false;
        if (usesIdat && rect != ImageWindow(0, 0, width, height))
            return false;
        frame = AnimationFrameControl(rect, AnimationDelay(read16(data, 20), read16(data, 22)),
            cast(AnimationDisposal)data[24], cast(AnimationBlend)data[25]);
        return true;
    }

    package(imageio) AnimationFrameInspection scanApng(scope const(ubyte)[] encoded,
        bool selectFrame, size_t wanted, size_t maximumFrames, out ApngFrameRange selected) @safe
    {
        AnimationFrameInspection result;
        result.sequence.format = format;
        ulong nextSequence;
        size_t declared, count, currentBytes, defaultBytes;
        bool seenIdat, idatClosed, currentUsesIdat, seenTransparency;

        for (size_t offset = pngSignature.length; offset < encoded.length;)
        {
            if (encoded.length - offset < 12)
                return animationFailure(E.truncatedInput, format);
            const length = read32(encoded, offset);
            if (length > encoded.length - offset - 12)
                return animationFailure(E.truncatedInput, format);
            if (length > int.max)
                return animationFailure(E.malformedInput, format);
            const payloadEnd = offset + 8 + length;
            const type = read32(encoded, offset + 4);
            const data = encoded[offset + 8 .. payloadEnd];
            if (crc32(encoded[offset + 4 .. payloadEnd]) != read32(encoded, payloadEnd))
                return animationFailure(E.checksumFailure, format);
            if (offset == pngSignature.length && type != ihdr)
                return animationFailure(E.malformedInput, format);
            if (seenIdat && type != idat)
                idatClosed = true;

            switch (type)
            {
                case ihdr:
                    if (offset != pngSignature.length || length != 13 || data[10] != 0
                        || data[11] != 0 || data[12] > 1)
                        return animationFailure(E.malformedInput, format);
                    result.sequence.width = read32(data, 0);
                    result.sequence.height = read32(data, 4);
                    if (result.sequence.width == 0 || result.sequence.height == 0
                        || result.sequence.width > int.max || result.sequence.height > int.max)
                        return animationFailure(E.malformedInput, format);
                    // Static PNGs can have other colour types. Delay the subset
                    // decision until acTL identifies a sequence.
                    result.sequence.pixels = data[9] == 3
                        ? AnimationPixelFormat.indexed8 : AnimationPixelFormat.rgba8;
                    break;

                case actl:
                    if (length != 8 || declared != 0 || seenIdat)
                        return animationFailure(E.malformedInput, format);
                    declared = read32(data, 0);
                    if (declared == 0)
                        return animationFailure(E.malformedInput, format);
                    if (declared > maximumFrames)
                        return animationFailure(E.sizeLimit, format);
                    if (encoded[24] != 8 || (encoded[25] != 3 && encoded[25] != 6) || encoded[28] != 0)
                        return animationFailure(E.unsupportedRepresentation, format);
                    result.sequence.loop = AnimationLoop(AnimationLoopKind.playCount, read32(data, 4));
                    break;

                case plte:
                    if (seenIdat || result.palette.length != 0 || length == 0 || length > 768
                        || length % 3 != 0)
                        return animationFailure(E.malformedInput, format);
                    result.palette.length = cast(ushort)(length / 3);
                    foreach (index; 0 .. cast(size_t)result.palette.length)
                    {
                        result.palette.entries[index][0 .. 3] = data[index * 3 .. index * 3 + 3];
                        result.palette.entries[index][3] = 255;
                    }
                    break;

                case trns:
                    if (result.sequence.pixels == AnimationPixelFormat.indexed8)
                    {
                        if (seenTransparency || seenIdat || length == 0 || length > result.palette.length)
                            return animationFailure(E.malformedInput, format);
                        foreach (index, alpha; data)
                            result.palette.entries[index][3] = alpha;
                        seenTransparency = true;
                    }
                    else if (encoded[25] == 6)
                        return animationFailure(E.malformedInput, format);
                    break;

                case fctl:
                    if (declared == 0 || length != 26 || read32(data, 0) != nextSequence++
                        || count == declared || (count != 0 && currentBytes == 0))
                        return animationFailure(E.malformedInput, format);
                    currentUsesIdat = !seenIdat;
                    if (currentUsesIdat && count != 0)
                        return animationFailure(E.malformedInput, format);
                    if (count == 0)
                        result.sequence.separateDefaultImage = seenIdat;
                    AnimationFrameControl frame;
                    if (!readControl(data, frame, result.sequence.width, result.sequence.height,
                        currentUsesIdat))
                        return animationFailure(E.malformedInput, format);
                    if (selectFrame && count == wanted)
                    {
                        result.control = frame;
                        selected.usesIdat = currentUsesIdat;
                    }
                    ++count;
                    currentBytes = 0;
                    break;

                case idat:
                    if (idatClosed || (result.sequence.pixels == AnimationPixelFormat.indexed8
                        && result.palette.length == 0))
                        return animationFailure(E.malformedInput, format);
                    seenIdat = true;
                    defaultBytes += length;
                    if (currentUsesIdat)
                        currentBytes += length;
                    break;

                case fdat:
                    if (declared == 0 || count == 0 || !seenIdat || currentUsesIdat || length < 4
                        || read32(data, 0) != nextSequence++)
                        return animationFailure(E.malformedInput, format);
                    currentBytes += length - 4;
                    break;

                case iend:
                    if (length != 0 || payloadEnd + 4 != encoded.length || defaultBytes == 0)
                        return animationFailure(E.malformedInput, format);
                    if (declared == 0)
                        return animationFailure(E.unsupportedRepresentation, format);
                    if (count != declared || currentBytes == 0)
                        return animationFailure(E.malformedInput, format);
                    if (selectFrame && wanted >= count)
                        return animationFailure(E.invalidFrame, format);
                    result.sequence.frameCount = count;
                    result.sequence.error = E.none;
                    if (result.sequence.pixels != AnimationPixelFormat.indexed8)
                        result.palette = AnimationPalette.init;
                    return result;

                default:
                    foreach (letter; encoded[offset + 4 .. offset + 8])
                        if ((letter < 'A' || letter > 'Z') && (letter < 'a' || letter > 'z'))
                            return animationFailure(E.malformedInput, format);
                    if ((encoded[offset + 4] & 0x20) == 0)
                        return animationFailure(E.unsupportedRepresentation, format);
                    break;
            }

            if (selectFrame && count != 0 && count - 1 == wanted
                && (type == fdat || (type == idat && currentUsesIdat)))
            {
                if (selected.start == 0)
                    selected.start = offset;
                selected.end = payloadEnd + 4;
                selected.bytes = currentBytes;
            }
            offset = payloadEnd + 4;
        }
        return animationFailure(E.truncatedInput, format);
    }

    private void copyFrameStream(scope const(ubyte)[] encoded, ApngFrameRange data,
        scope ubyte[] compressed) @safe
    {
        size_t copied;
        for (size_t offset = data.start; offset < data.end;)
        {
            const length = read32(encoded, offset);
            const type = read32(encoded, offset + 4);
            const next = offset + 12 + length;
            if (type == (data.usesIdat ? idat : fdat))
            {
                const bytes = encoded[offset + (data.usesIdat ? 8 : 12) .. next - 4];
                compressed[copied .. copied + bytes.length] = bytes;
                copied += bytes.length;
            }
            offset = next;
        }
    }

    package(imageio) AnimationFrameOutcome readApngFrame(scope const(ubyte)[] encoded,
        size_t index, AnimationReadLimits limits) @safe
    {
        ApngFrameRange data;
        auto frame = scanApng(encoded, true, index, limits.maximumFrames, data);
        if (!frame.complete)
            return AnimationFrameOutcome(frame);

        const rect = frame.control.rectangle;
        const indexed = frame.sequence.pixels == AnimationPixelFormat.indexed8;
        const components = indexed ? 1 : 4;
        const row = cast(ulong)rect.width * components;
        const scratch = limits.image.maximumScratchBytes;
        if (rect.width > limits.image.maximumPixels / rect.height
            || row > limits.image.maximumOutputBytes / rect.height
            || data.bytes > scratch || row + 1 > (scratch - data.bytes) / rect.height)
            return AnimationFrameOutcome(animationFailure(E.sizeLimit, format));

        const stride = cast(size_t)row;
        auto compressed = new ubyte[data.bytes];
        copyFrameStream(encoded, data, compressed);
        auto filtered = new ubyte[(stride + 1) * rect.height];
        InflateWorkspace workspace;
        const decoded = inflateZlib(compressed, filtered, workspace, DecodeLimits(filtered.length));
        if (decoded.status != DecodeStatus.done)
        {
            if (decoded.error.code == ErrorCode.truncatedInput)
                return AnimationFrameOutcome(animationFailure(E.truncatedInput, format));
            return AnimationFrameOutcome(animationFailure(E.codecFailure, format));
        }
        if (decoded.produced != filtered.length || decoded.consumed != compressed.length)
            return AnimationFrameOutcome(animationFailure(E.malformedInput, format));

        auto pixels = new ubyte[stride * rect.height];
        const filteredStride = stride + 1;
        foreach (y; 0 .. rect.height)
        {
            const start = y * filteredStride;
            auto current = filtered[start .. start + filteredStride];
            const previous = y == 0 ? null : filtered[start - stride .. start];
            if (!unfilterRow(current, previous, components))
                return AnimationFrameOutcome(animationFailure(E.malformedInput, format));
            if (indexed)
                foreach (sample; current[1 .. $])
                    if (sample >= frame.palette.length)
                        return AnimationFrameOutcome(animationFailure(E.malformedInput, format));
            pixels[y * stride .. (y + 1) * stride] = current[1 .. $];
        }

        auto info = ImageRegionInfo(rect.width, rect.height, components, SampleFormat.u8,
            PixelLayout.interleaved, stride, components);
        info.sourceModel = indexed ? SourceModel.unknown : SourceModel.rgb;
        info.representation.samples = SampleRepresentation(SampleNumericType.unsignedInteger,
            8, SamplePacking.byteAligned, ByteOrder.notApplicable, MetadataState.known);
        info.representation.palette = indexed ? MetadataState.known : MetadataState.absent;
        info.representation.cfa = MetadataState.absent;
        info.representation.alpha = AlphaInfo(MetadataState.absent);
        if (!indexed)
            info.representation.alpha = AlphaInfo(MetadataState.known, AlphaSignal.unassociated, 3);
        else
            foreach (ref entry; frame.palette.entries[0 .. frame.palette.length])
                if (entry[3] != 255)
                {
                    info.representation.alpha = AlphaInfo(MetadataState.known, AlphaSignal.paletteTable);
                    break;
                }

        const cost = ImageReadCost(ImageReadPath.animationFrame, encoded.length, pixels.length,
            pixels.length, 1);
        return AnimationFrameOutcome(frame,
            ImageRegion(info, rect.x, rect.y, pixels, null, PixelStorage.owned), cost);
    }

    private struct Output
    {
        ByteSink sink;
        size_t limit;
        ImageWriteResult result;

        bool put(scope const(ubyte)[] bytes) @safe
        {
            const write = writeEncodedBuffer(sink, bytes);
            result.bytesWritten += write.bytesWritten;
            result.error = write.error;
            return result.complete;
        }

        bool chunk(uint type, scope const(ubyte)[] data, scope const(ubyte)[] prefix = null) @safe
        {
            const size = cast(ulong)data.length + prefix.length;
            if (size > int.max || size + 12 > limit - result.bytesWritten)
            {
                result.error = W.outputLimitExceeded;
                return false;
            }

            ubyte[8] header;
            put32(header[], 0, cast(uint)size);
            put32(header[], 4, type);
            Crc32 crc;
            crc.update(header[4 .. $]);
            crc.update(prefix);
            crc.update(data);
            ubyte[4] checksum;
            put32(checksum[], 0, crc.value);
            return put(header[]) && (prefix.length == 0 || put(prefix))
                && (data.length == 0 || put(data)) && put(checksum[]);
        }
    }

    private bool writePalette(ref Output output, in AnimationPalette palette) @safe
    {
        ubyte[768] rgb;
        ubyte[256] alpha;
        size_t alphaLength;
        foreach (i; 0 .. cast(size_t)palette.length)
        {
            rgb[i * 3 .. i * 3 + 3] = palette.entries[i][0 .. 3];
            alpha[i] = palette.entries[i][3];
            if (alpha[i] != 255)
                alphaLength = i + 1;
        }
        return output.chunk(plte, rgb[0 .. palette.length * 3])
            && (alphaLength == 0 || output.chunk(trns, alpha[0 .. alphaLength]));
    }

    package(imageio) ImageWriteResult writeApng(ByteSink sink, in AnimationEncodeRequest request,
        scope AnimationFrameProvider provider, AnimationWriteOptions options) @safe
    {
        const indexed = request.pixels == AnimationPixelFormat.indexed8;
        if (request.width == 0 || request.height == 0 || request.width > int.max
            || request.height > int.max || request.frameCount == 0)
            return ImageWriteResult(W.invalidDimensions);
        // fcTL and fdAT each consume sequence numbers for nondefault frames.
        if (request.frameCount > options.maximumFrames || request.frameCount > int.max)
            return ImageWriteResult(W.outputLimitExceeded);
        if ((!indexed && request.pixels != AnimationPixelFormat.rgba8)
            || (indexed && (request.palette.length == 0 || request.palette.length > 256))
            || (!indexed && request.palette.length != 0))
            return ImageWriteResult(W.unsupportedRepresentation);
        if (options.sharedOptions.maximumOutputBytes < pngSignature.length)
            return ImageWriteResult(W.outputLimitExceeded);

        Output output = Output(sink, options.sharedOptions.maximumOutputBytes);
        ubyte[13] header;
        put32(header[], 0, request.width);
        put32(header[], 4, request.height);
        header[8] = 8;
        header[9] = indexed ? 3 : 6;
        ubyte[8] animation;
        put32(animation[], 0, request.frameCount);
        put32(animation[], 4, request.playCount);
        if (!output.put(pngSignature[]) || !output.chunk(ihdr, header[])
            || !output.chunk(actl, animation[]) || (indexed && !writePalette(output, request.palette)))
            return output.result;

        const components = indexed ? 1 : 4;
        const scratch = options.sharedOptions.maximumScratchBytes;
        ubyte[] filtered, compressed;
        uint sequence;
        foreach (index; 0 .. cast(size_t)request.frameCount)
        {
            AnimationFrameInput frame;
            try
                frame = provider(index);
            catch (Exception)
                return ImageWriteResult(W.sourceFailure, output.result.bytesWritten);
            const rect = frame.control.rectangle;
            if (!windowFits(rect, request.width, request.height)
                || (index == 0 && rect != ImageWindow(0, 0, request.width, request.height)))
                return ImageWriteResult(W.invalidDimensions, output.result.bytesWritten);
            if (frame.control.disposal > AnimationDisposal.previous || frame.control.blend > AnimationBlend.over)
                return ImageWriteResult(W.unsupportedRepresentation, output.result.bytesWritten);

            const row = cast(ulong)rect.width * components;
            const sourceError = checkSourceRows(cast(uint)rect.height, row, frame.data, frame.rowStride);
            if (sourceError != W.none)
                return ImageWriteResult(sourceError, output.result.bytesWritten);
            if (row + 1 > scratch / rect.height)
                return ImageWriteResult(W.outputLimitExceeded, output.result.bytesWritten);
            const filteredSize = cast(size_t)(row + 1) * rect.height;
            if (filteredSize > (int.max - 64) / 2)
                return ImageWriteResult(W.outputLimitExceeded, output.result.bytesWritten);
            const compressedCapacity = filteredSize * 2 + 64;
            if (compressedCapacity > scratch - filteredSize)
                return ImageWriteResult(W.outputLimitExceeded, output.result.bytesWritten);
            // Both capacities are monotone in filteredSize, so the pair can be
            // reused without growing one buffer independently of the other.
            if (filteredSize > filtered.length)
            {
                filtered = new ubyte[filteredSize];
                compressed = new ubyte[compressedCapacity];
            }

            const stride = cast(size_t)row;
            foreach (y; 0 .. rect.height)
            {
                const samples = frame.data[y * frame.rowStride .. y * frame.rowStride + stride];
                if (indexed)
                    foreach (sample; samples)
                        if (sample >= request.palette.length)
                            return ImageWriteResult(W.unsupportedRepresentation, output.result.bytesWritten);
                const start = y * (stride + 1);
                filtered[start] = 0;
                filtered[start + 1 .. start + stride + 1] = samples;
            }
            const encoded = encodeZlibStored(filtered[0 .. filteredSize], compressed);
            if (encoded.status != DecodeStatus.done)
                return ImageWriteResult(W.sourceFailure, output.result.bytesWritten);

            ubyte[26] control;
            put32(control[], 0, sequence++);
            put32(control[], 4, cast(uint)rect.width);
            put32(control[], 8, cast(uint)rect.height);
            put32(control[], 12, cast(uint)rect.x);
            put32(control[], 16, cast(uint)rect.y);
            put16(control[], 20, frame.control.delay.numerator);
            put16(control[], 22, frame.control.delay.denominator);
            control[24] = cast(ubyte)frame.control.disposal;
            control[25] = cast(ubyte)frame.control.blend;
            if (!output.chunk(fctl, control[]))
                return output.result;
            auto payload = compressed[0 .. encoded.produced];
            if (index == 0)
            {
                if (!output.chunk(idat, payload))
                    return output.result;
            }
            else
            {
                ubyte[4] prefix;
                put32(prefix[], 0, sequence++);
                if (!output.chunk(fdat, payload, prefix[]))
                    return output.result;
            }
        }
        output.chunk(iend, null);
        return output.result;
    }
}
