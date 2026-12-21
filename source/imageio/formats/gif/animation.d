/** GIF87a/89a sequence structure and selected native frame decoding. */
module imageio.formats.gif.animation;

import imageio.animation;
import imageio.core.selection : gifEnabled;
import imageio.format : ImageFormat;
import imageio.io : ImageReadError;
import imageio.read : ImageWindow, windowFits;

private alias E = ImageReadError;
private enum format = ImageFormat.gif;

private ushort little16(scope const(ubyte)[] data, size_t offset) @safe pure nothrow @nogc
{
    return cast(ushort)(data[offset] | (data[offset + 1] << 8));
}

private size_t colorTableSize(ubyte packed) @safe pure nothrow @nogc
{
    return (packed & 0x80) == 0 ? 0 : 1U << ((packed & 7) + 1);
}

/** Walk the container's length-prefixed sub-blocks while retaining no payload. */
private bool skipSubBlocks(scope const(ubyte)[] data, ref size_t offset, out size_t bytes)
@safe pure nothrow @nogc
{
    while (offset < data.length)
    {
        const length = data[offset++];
        if (length == 0)
            return true;
        if (length > data.length - offset)
            return false;
        offset += length;
        bytes += length;
    }
    return false;
}

private struct GraphicsControl
{
    AnimationDelay delay = AnimationDelay(0, 100);
    AnimationDisposal disposal = AnimationDisposal.unspecified;
    int transparentIndex = -1;
}

private E readExtension(scope const(ubyte)[] data, ref size_t offset, ref GraphicsControl control,
    ref bool haveControl, ref AnimationLoop loop) @safe pure nothrow @nogc
{
    if (offset >= data.length)
        return E.truncatedInput;
    const label = data[offset++];
    if (label == 0xf9)
    {
        if (data.length - offset < 6)
            return E.truncatedInput;
        const flags = data[offset + 1];
        const disposal = (flags >> 2) & 7;
        if (haveControl || data[offset] != 4 || data[offset + 5] != 0 || (flags & 0xe0) != 0)
            return E.malformedInput;
        if (disposal > 3 || (flags & 2) != 0)
            return E.unsupportedRepresentation;
        control.delay = AnimationDelay(little16(data, offset + 2), 100);
        control.disposal = disposal == 0 ? AnimationDisposal.unspecified
            : cast(AnimationDisposal)(disposal - 1);
        control.transparentIndex = (flags & 1) != 0 ? data[offset + 4] : -1;
        haveControl = true;
        offset += 6;
        return E.none;
    }

    // Plain-text graphics have their own rendering scope and consume a GCE.
    if (label == 0x01)
        return E.unsupportedRepresentation;
    if (label == 0xff)
    {
        if (data.length - offset < 12)
            return E.truncatedInput;
        if (data[offset] != 11)
            return E.malformedInput;
        const app = data[offset + 1 .. offset + 12];
        offset += 12;
        if (app == cast(const(ubyte)[])"NETSCAPE2.0" || app == cast(const(ubyte)[])"ANIMEXTS1.0")
        {
            if (data.length - offset < 5)
                return E.truncatedInput;
            if (data[offset] != 3 || data[offset + 1] != 1 || data[offset + 4] != 0
                || loop.kind != AnimationLoopKind.unspecified)
                return E.malformedInput;
            loop = AnimationLoop(AnimationLoopKind.repeatCount, little16(data, offset + 2));
            offset += 5;
            return E.none;
        }
    }
    size_t bytes;
    return skipSubBlocks(data, offset, bytes) ? E.none : E.truncatedInput;
}

package(imageio) struct GifFrameRange
{
    size_t start, bytes;
    ubyte minimumCodeSize;
}

package(imageio) AnimationFrameInspection inspectGif(scope const(ubyte)[] data,
    bool selectFrame, size_t wanted, size_t maximumFrames, out GifFrameRange selected) @safe
{
    if (data.length < 13)
        return animationFailure(E.truncatedInput, format);

    AnimationFrameInspection result;
    result.sequence.format = format;
    result.sequence.pixels = AnimationPixelFormat.indexed8;
    result.sequence.width = little16(data, 6);
    result.sequence.height = little16(data, 8);
    if (result.sequence.width == 0 || result.sequence.height == 0)
        return animationFailure(E.malformedInput, format);
    const globalColors = colorTableSize(data[10]);
    const globalEnd = 13 + globalColors * 3;
    if (globalEnd > data.length)
        return animationFailure(E.truncatedInput, format);
    if (globalColors != 0)
    {
        if (data[11] >= globalColors)
            return animationFailure(E.malformedInput, format);
        result.sequence.backgroundIndex = data[11];
        const entry = 13 + cast(size_t)data[11] * 3;
        result.sequence.backgroundRgb[] = data[entry .. entry + 3];
    }

    bool haveControl;
    GraphicsControl control;
    size_t offset = globalEnd;
    while (offset < data.length)
    {
        const marker = data[offset++];
        if (marker == 0x3b)
        {
            if (result.sequence.frameCount == 0 || haveControl || offset != data.length)
                return animationFailure(E.malformedInput, format);
            if (selectFrame && wanted >= result.sequence.frameCount)
                return animationFailure(E.invalidFrame, format);
            result.sequence.error = E.none;
            return result;
        }
        if (marker == 0x21)
        {
            const error = readExtension(data, offset, control, haveControl, result.sequence.loop);
            if (error != E.none)
                return animationFailure(error, format);
            continue;
        }
        if (marker != 0x2c)
            return animationFailure(E.malformedInput, format);
        if (result.sequence.frameCount >= maximumFrames)
            return animationFailure(E.sizeLimit, format);
        if (data.length - offset < 9)
            return animationFailure(E.truncatedInput, format);

        const rect = ImageWindow(little16(data, offset), little16(data, offset + 2),
            little16(data, offset + 4), little16(data, offset + 6));
        const packed = data[offset + 8];
        if (!windowFits(rect, result.sequence.width, result.sequence.height) || (packed & 0x18) != 0)
            return animationFailure(E.malformedInput, format);
        offset += 9;

        const localColors = colorTableSize(packed);
        const colors = localColors == 0 ? globalColors : localColors;
        const paletteStart = localColors == 0 ? 13 : offset;
        if (colors == 0)
            return animationFailure(E.unsupportedRepresentation, format);
        if (localColors * 3 >= data.length - offset)
            return animationFailure(E.truncatedInput, format);
        if (control.transparentIndex >= cast(int)colors)
            return animationFailure(E.malformedInput, format);

        if (selectFrame && result.sequence.frameCount == wanted)
        {
            result.control = AnimationFrameControl(rect, control.delay, control.disposal,
                control.transparentIndex >= 0 ? AnimationBlend.over : AnimationBlend.source);
            result.interlaced = (packed & 0x40) != 0;
            result.palette.length = cast(ushort)colors;
            foreach (index; 0 .. colors)
            {
                const entry = paletteStart + index * 3;
                result.palette.entries[index][0 .. 3] = data[entry .. entry + 3];
                result.palette.entries[index][3] = index == control.transparentIndex ? 0 : 255;
            }
        }

        offset += localColors * 3;
        const minimumCodeSize = data[offset++];
        if (minimumCodeSize < 2 || minimumCodeSize > 8)
            return animationFailure(E.malformedInput, format);
        const start = offset;
        size_t bytes;
        if (!skipSubBlocks(data, offset, bytes))
            return animationFailure(E.truncatedInput, format);
        if (bytes == 0)
            return animationFailure(E.malformedInput, format);
        if (selectFrame && result.sequence.frameCount == wanted)
            selected = GifFrameRange(start, bytes, minimumCodeSize);
        haveControl = false;
        control = GraphicsControl.init;
        ++result.sequence.frameCount;
    }
    return animationFailure(E.truncatedInput, format);
}

static if (gifEnabled)
{
    import compression.core : DecodeLimits, DecodeStatus, ErrorCode, Result;
    import compression.lzw : GifLzwState, LzwWorkspace, decodeGifLzw;

    private E gifDecodeError(Result result) @safe pure nothrow @nogc
    {
        return result.error.code == ErrorCode.truncatedInput ? E.truncatedInput : E.malformedInput;
    }

    /** Decode rows in GIF pass order into their final positions. The LZW
        workspace carries an unfinished phrase into the next destination row.
     */
    private E decodeInterlaced(scope const(ubyte)[] compressed, scope ubyte[] output,
        size_t width, size_t height, ubyte minimum) @safe
    {
        GifLzwState state;
        state.reset(minimum, DecodeLimits(output.length));
        LzwWorkspace workspace;
        immutable starts = [0, 4, 2, 1];
        immutable steps = [8, 8, 4, 2];
        size_t copied, rows;
        foreach (pass; 0 .. starts.length)
        {
            for (size_t y = starts[pass]; y < height; y += steps[pass])
            {
                auto pixels = output[y * width .. (y + 1) * width];
                const decoded = decodeGifLzw(state, workspace, compressed[copied .. $], pixels, true);
                copied += decoded.consumed;
                ++rows;
                if (decoded.status == DecodeStatus.error)
                    return gifDecodeError(decoded);
                const expected = rows == height ? DecodeStatus.done : DecodeStatus.needOutput;
                if (decoded.produced != width || decoded.status != expected)
                    return E.malformedInput;
            }
        }
        return copied == compressed.length ? E.none : E.malformedInput;
    }

    package(imageio) AnimationFrameOutcome readGifFrame(scope const(ubyte)[] data,
        size_t index, AnimationReadLimits limits) @safe
    {
        GifFrameRange selected;
        auto frame = inspectGif(data, true, index, limits.maximumFrames, selected);
        if (!frame.complete)
            return AnimationFrameOutcome(frame);
        const rect = frame.control.rectangle;
        if (rect.width > limits.image.maximumPixels / rect.height
            || rect.width > limits.image.maximumOutputBytes / rect.height
            || selected.bytes > limits.image.maximumScratchBytes)
            return AnimationFrameOutcome(animationFailure(E.sizeLimit, format));

        auto compressed = new ubyte[selected.bytes];
        size_t written;
        for (size_t offset = selected.start; data[offset] != 0;)
        {
            const length = data[offset++];
            compressed[written .. written + length] = data[offset .. offset + length];
            written += length;
            offset += length;
        }

        auto pixels = new ubyte[rect.width * rect.height];
        if (frame.interlaced)
        {
            const error = decodeInterlaced(compressed, pixels, rect.width, rect.height,
                selected.minimumCodeSize);
            if (error != E.none)
                return AnimationFrameOutcome(animationFailure(error, format));
        }
        else
        {
            LzwWorkspace workspace;
            const decoded = decodeGifLzw(compressed, pixels, selected.minimumCodeSize, workspace,
                DecodeLimits(pixels.length));
            if (decoded.status != DecodeStatus.done)
                return AnimationFrameOutcome(animationFailure(gifDecodeError(decoded), format));
            if (decoded.produced != pixels.length || decoded.consumed != compressed.length)
                return AnimationFrameOutcome(animationFailure(E.malformedInput, format));
        }

        foreach (sample; pixels)
            if (sample >= frame.palette.length)
                return AnimationFrameOutcome(animationFailure(E.malformedInput, format));
        return nativeAnimationFrame(frame, pixels, data.length);
    }
}
