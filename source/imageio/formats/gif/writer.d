/** GIF89a sequence writing over compression-d's native GIF LZW codec. */
module imageio.formats.gif.writer;

import imageio.core.selection : gifEnabled;

static if (gifEnabled)
{
    import compression.core : DecodeStatus;
    import compression.lzw : GifLzwEncodeWorkspace, encodeGifLzw, gifLzwMaximumEncodedBytes;
    import imageio.animation;
    import imageio.io : ImageWriteError, ImageWriteResult, checkSourceRows, EncodedSink;
    import imageio.read : windowFits;
    import transport : ByteSink;

    private alias W = ImageWriteError;

    private void put16(scope ubyte[] output, size_t offset, ushort value)
    @safe pure nothrow @nogc
    {
        output[offset] = cast(ubyte)value;
        output[offset + 1] = cast(ubyte)(value >> 8);
    }

    private struct GifPalette
    {
        ubyte bits;              // A power-of-two table with 1..8 bits per index.
        int transparent = -1;
    }

    private GifPalette checkPalette(in AnimationPalette palette) @safe pure nothrow @nogc
    {
        const length = palette.length;
        if (length < 2 || length > 256 || (length & (length - 1)) != 0)
            return GifPalette.init;
        GifPalette result;
        for (uint size = length; size > 1; size >>= 1)
            ++result.bits;
        foreach (index, ref entry; palette.entries[0 .. length])
        {
            if (entry[3] == 255)
                continue;
            if (entry[3] != 0 || result.transparent >= 0)
                return GifPalette.init;
            result.transparent = cast(int)index;
        }
        return result;
    }

    private bool writePalette(ref EncodedSink output, in AnimationPalette palette) @safe
    {
        ubyte[768] table;
        foreach (index, ref entry; palette.entries[0 .. palette.length])
            table[index * 3 .. index * 3 + 3] = entry[0 .. 3];
        return output.put(table[0 .. palette.length * 3]);
    }

    private bool writeLoop(ref EncodedSink output, uint playCount) @safe
    {
        if (playCount == 1)
            return true;
        ubyte[19] extension = [0x21, 0xff, 11, 'N', 'E', 'T', 'S', 'C', 'A', 'P',
            'E', '2', '.', '0', 3, 1, 0, 0, 0];
        put16(extension[], 16, playCount == 0 ? 0 : cast(ushort)(playCount - 1));
        return output.put(extension[]);
    }

    private bool writeFrame(ref EncodedSink output, in AnimationFrameInput frame,
        GifPalette palette, ushort delay, scope const(ubyte)[] compressed) @safe
    {
        const rect = frame.control.rectangle;
        const disposal = frame.control.disposal == AnimationDisposal.unspecified
            ? 0 : cast(ubyte)frame.control.disposal + 1;
        ubyte[18] header;
        header[0 .. 3] = [0x21, 0xf9, 4];
        header[3] = cast(ubyte)(disposal << 2);
        if (palette.transparent >= 0)
        {
            header[3] |= 1;
            header[6] = cast(ubyte)palette.transparent;
        }
        put16(header[], 4, delay);
        header[8] = 0x2c;
        put16(header[], 9, cast(ushort)rect.x);
        put16(header[], 11, cast(ushort)rect.y);
        put16(header[], 13, cast(ushort)rect.width);
        put16(header[], 15, cast(ushort)rect.height);
        if (frame.palette.length != 0)
            header[17] = cast(ubyte)(0x80 | (palette.bits - 1));

        // Include the block length markers and the zero terminator.
        const blocks = (cast(ulong)compressed.length + 254) / 255;
        const bytes = 20UL + compressed.length + blocks + frame.palette.length * 3;
        if (bytes > output.limit - output.result.bytesWritten)
        {
            output.result.error = W.outputLimitExceeded;
            return false;
        }
        if (!output.put(header[]) || (frame.palette.length != 0 && !writePalette(output, frame.palette)))
            return false;
        ubyte[1] codeSize = [palette.bits < 2 ? 2 : palette.bits];
        if (!output.put(codeSize[]))
            return false;

        for (size_t offset; offset < compressed.length;)
        {
            const remaining = compressed.length - offset;
            const size = remaining < 255 ? remaining : 255;
            ubyte[256] subBlock;
            subBlock[0] = cast(ubyte)size;
            subBlock[1 .. size + 1] = compressed[offset .. offset + size];
            if (!output.put(subBlock[0 .. size + 1]))
                return false;
            offset += size;
        }
        ubyte[1] terminator;
        return output.put(terminator[]);
    }

    package(imageio) ImageWriteResult writeGif(ByteSink sink, in AnimationEncodeRequest request,
        scope AnimationFrameProvider provider, AnimationWriteOptions options) @safe
    {
        if (request.width == 0 || request.height == 0 || request.width > ushort.max
            || request.height > ushort.max || request.frameCount == 0)
            return ImageWriteResult(W.invalidDimensions);
        if (request.frameCount > options.maximumFrames)
            return ImageWriteResult(W.outputLimitExceeded);

        const globalPalette = checkPalette(request.palette);
        if (request.pixels != AnimationPixelFormat.indexed8 || globalPalette.bits == 0
            || request.backgroundIndex >= request.palette.length || request.playCount > 65_536)
            return ImageWriteResult(W.unsupportedRepresentation);

        auto output = EncodedSink(sink, options.sharedOptions.maximumOutputBytes);
        ubyte[13] header;
        header[0 .. 6] = cast(const(ubyte)[])"GIF89a";
        put16(header[], 6, cast(ushort)request.width);
        put16(header[], 8, cast(ushort)request.height);
        header[10] = cast(ubyte)(0xf0 | (globalPalette.bits - 1));
        header[11] = request.backgroundIndex;
        if (!output.put(header[]) || !writePalette(output, request.palette)
            || !writeLoop(output, request.playCount))
            return output.result;

        const scratch = options.sharedOptions.maximumScratchBytes;
        GifLzwEncodeWorkspace workspace;
        ubyte[] rows, compressed;
        foreach (index; 0 .. cast(size_t)request.frameCount)
        {
            AnimationFrameInput frame;
            try
                frame = provider(index);
            catch (Exception)
                return ImageWriteResult(W.sourceFailure, output.result.bytesWritten);

            const rect = frame.control.rectangle;
            if (!windowFits(rect, request.width, request.height))
                return ImageWriteResult(W.invalidDimensions, output.result.bytesWritten);

            const local = frame.palette.length != 0;
            const palette = local ? checkPalette(frame.palette) : globalPalette;
            const blend = palette.transparent >= 0 ? AnimationBlend.over : AnimationBlend.source;
            const delay = cast(uint)frame.control.delay.numerator * 100;
            const ticks = frame.control.delay.ticksPerSecond;
            if (palette.bits == 0 || frame.control.blend != blend
                || frame.control.disposal > AnimationDisposal.unspecified
                || delay % ticks != 0 || delay / ticks > ushort.max)
                return ImageWriteResult(W.unsupportedRepresentation, output.result.bytesWritten);

            const sourceError = checkSourceRows(cast(uint)rect.height, rect.width,
                frame.data, frame.rowStride);
            if (sourceError != W.none)
                return ImageWriteResult(sourceError, output.result.bytesWritten);

            const samples = rect.width * rect.height;
            const capacity = gifLzwMaximumEncodedBytes(samples);
            if (capacity == size_t.max || samples > scratch || capacity > scratch - samples)
                return ImageWriteResult(W.outputLimitExceeded, output.result.bytesWritten);

            // Reuse a single pair of buffers when the caller provides padded
            // rows and when frames are progressively smaller.
            if (rows.length < samples)
            {
                rows = new ubyte[samples];
                compressed = new ubyte[capacity];
            }

            const colorCount = local ? frame.palette.length : request.palette.length;
            foreach (y; 0 .. rect.height)
            {
                const row = frame.data[y * frame.rowStride .. y * frame.rowStride + rect.width];
                foreach (sample; row)
                    if (sample >= colorCount)
                        return ImageWriteResult(W.unsupportedRepresentation, output.result.bytesWritten);
                rows[y * rect.width .. (y + 1) * rect.width] = row;
            }

            const encoded = encodeGifLzw(rows[0 .. samples], compressed,
                palette.bits < 2 ? 2 : palette.bits, workspace);
            if (encoded.status != DecodeStatus.done)
                return ImageWriteResult(W.sourceFailure, output.result.bytesWritten);
            if (!writeFrame(output, frame, palette, cast(ushort)(delay / ticks),
                compressed[0 .. encoded.produced]))
                return output.result;
        }

        immutable ubyte[1] trailer = [0x3b];
        output.put(trailer[]);
        return output.result;
    }
}
