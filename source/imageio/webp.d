/** Bounded WebP RIFF framing and technical declarations. */
module imageio.webp;

import imageio.io : ImageReadError;

private alias E = ImageReadError;

/// Encoding of the top-level still-image payload.
enum WebpBitstream : ubyte { none, vp8, vp8l }

/// Payload location in the caller's original encoded slice.
struct WebpChunkRange
{
    size_t offset, length;
    @property bool present() const @safe pure nothrow @nogc { return offset != 0; }
}

/// Limits for scanning one complete WebP resource.
struct WebpInspectLimits
{
    size_t maximumEncodedBytes = 64 * 1024 * 1024;
    size_t maximumChunks = 4096;
}

/// Technical RIFF declarations. Offsets refer to the original encoded slice.
struct WebpInspection
{
    ImageReadError error = E.unsupportedFormat;
    uint width, height;         /// Canvas for extended WebP, encoded size for simple WebP.
    WebpBitstream bitstream;   /// Present for a top-level still image.
    bool extended;
    bool animated;
    bool alphaDeclared;        /// VP8X alpha flag or the VP8L header hint.
    size_t frames;             /// Number of framed ANMF chunks for animation.
    size_t unknownChunks;      /// Opaque top-level chunks.
    WebpChunkRange image, alpha, icc, exif, xmp;

    @property bool complete() const @safe pure nothrow @nogc { return error == E.none; }
}

private enum uint vp8 = 0x20385056, vp8l = 0x4c385056, vp8x = 0x58385056,
    alph = 0x48504c41, iccp = 0x50434349, exif = 0x46495845, xmp = 0x20504d58,
    anim = 0x4d494e41, anmf = 0x464d4e41;

private uint read24(scope const(ubyte)[] data, size_t offset) @safe pure nothrow @nogc
{
    return data[offset] | (cast(uint)data[offset + 1] << 8) | (cast(uint)data[offset + 2] << 16);
}

private uint read32(scope const(ubyte)[] data, size_t offset) @safe pure nothrow @nogc
{
    return read24(data, offset) | (cast(uint)data[offset + 3] << 24);
}

private E frameHeader(uint type, scope const(ubyte)[] payload, out uint width, out uint height,
    out bool alphaHint) @safe pure nothrow @nogc
{
    if (type == vp8l)
    {
        if (payload.length < 5)
            return E.truncatedInput;
        const header = read32(payload, 1);
        if (payload[0] != 0x2f || (header >> 29) != 0)
            return E.malformedInput;
        width = (header & 0x3fff) + 1;
        height = ((header >> 14) & 0x3fff) + 1;
        alphaHint = (header & (1U << 28)) != 0;
    }
    else
    {
        if (payload.length < 10)
            return E.truncatedInput;
        if ((payload[0] & 1) != 0 || payload[3 .. 6] != cast(const(ubyte)[])"\x9d\x01\x2a")
            return E.malformedInput;
        width = read24(payload, 6) & 0x3fff;
        height = (payload[8] | (cast(uint)payload[9] << 8)) & 0x3fff;
        if (!width || !height)
            return E.malformedInput;
    }
    return E.none;
}

private bool frameFits(scope const(ubyte)[] data, uint canvasWidth, uint canvasHeight)
@safe pure nothrow @nogc
{
    const x = read24(data, 0) * 2;
    const y = read24(data, 3) * 2;
    const width = read24(data, 6) + 1;
    const height = read24(data, 9) + 1;
    return x < canvasWidth && y < canvasHeight && width <= canvasWidth - x
        && height <= canvasHeight - y;
}

private bool record(ref WebpChunkRange field, WebpChunkRange data) @safe pure nothrow @nogc
{
    if (field.present)
        return false;
    field = data;
    return true;
}

/** Inspect one complete RIFF resource without decoding pixels or metadata.
    Metadata and animation ranges describe framing only. ANMF compressed
    contents remain opaque. Inspection borrows no input and allocates nothing.
 */
WebpInspection inspectWebp(scope const(ubyte)[] encoded, WebpInspectLimits limits = WebpInspectLimits.init)
@safe pure nothrow @nogc
{
    if (encoded.length > limits.maximumEncodedBytes)
        return WebpInspection(E.sizeLimit);
    if (encoded.length < 12)
        return WebpInspection(E.truncatedInput);
    if (encoded[0 .. 4] != cast(const(ubyte)[])"RIFF"
        || encoded[8 .. 12] != cast(const(ubyte)[])"WEBP")
        return WebpInspection(E.unsupportedFormat);
    const declared = read32(encoded, 4);
    if (declared < 4 || (declared & 1) != 0)
        return WebpInspection(E.malformedInput);
    if (declared > encoded.length - 8)
        return WebpInspection(E.truncatedInput);
    if (declared != encoded.length - 8)
        return WebpInspection(E.malformedInput);

    WebpInspection result;
    size_t count;
    ubyte flags;
    bool seenAnimation, seenStillAlpha;
    for (size_t offset = 12; offset < encoded.length;)
    {
        if (count++ >= limits.maximumChunks)
            return WebpInspection(E.sizeLimit);
        if (encoded.length - offset < 8)
            return WebpInspection(E.truncatedInput);
        const type = read32(encoded, offset);
        const size = read32(encoded, offset + 4);
        const start = offset + 8;
        if (size > encoded.length - start || (size & 1) > encoded.length - start - size)
            return WebpInspection(E.truncatedInput);
        const end = start + size;
        if ((size & 1) != 0 && encoded[end] != 0)
            return WebpInspection(E.malformedInput);
        const data = encoded[start .. end];
        const range = WebpChunkRange(start, size);

        if (count == 1 && type != vp8 && type != vp8l && type != vp8x)
            return WebpInspection(E.malformedInput);
        switch (type)
        {
            case vp8x:
                if (count != 1 || size != 10)
                    return WebpInspection(E.malformedInput);
                flags = data[0];
                result.extended = true;
                result.animated = (flags & 2) != 0;
                result.alphaDeclared = (flags & 16) != 0;
                result.width = read24(data, 4) + 1;
                result.height = read24(data, 7) + 1;
                if (cast(ulong)result.width * result.height > uint.max)
                    return WebpInspection(E.malformedInput);
                break;

            case vp8, vp8l:
                if (result.animated || !record(result.image, range))
                    return WebpInspection(E.malformedInput);
                if (result.alpha.present && type != vp8)
                    return WebpInspection(E.malformedInput);
                uint width, height;
                const error = frameHeader(type, data, width, height, seenStillAlpha);
                if (error != E.none)
                    return WebpInspection(error);
                if (result.extended && (result.width != width || result.height != height))
                    return WebpInspection(E.malformedInput);
                result.width = width;
                result.height = height;
                result.bitstream = type == vp8 ? WebpBitstream.vp8 : WebpBitstream.vp8l;
                if (!result.extended)
                    result.alphaDeclared = seenStillAlpha;
                break;

            case alph:
                if (!result.extended || result.animated || result.image.present || size < 1
                    || !record(result.alpha, range))
                    return WebpInspection(E.malformedInput);
                break;

            case iccp:
                if (!result.extended || result.image.present || result.alpha.present || seenAnimation || size == 0
                    || !record(result.icc, range))
                    return WebpInspection(E.malformedInput);
                break;

            case exif:
                if (!result.extended || !record(result.exif, range))
                    return WebpInspection(E.malformedInput);
                break;

            case xmp:
                if (!result.extended || !record(result.xmp, range))
                    return WebpInspection(E.malformedInput);
                break;

            case anim:
                if (result.extended && !result.animated)
                    break;
                if (!result.animated || seenAnimation || size != 6)
                    return WebpInspection(E.malformedInput);
                seenAnimation = true;
                break;

            case anmf:
                if (!seenAnimation || size < 24 || !frameFits(data, result.width, result.height))
                    return WebpInspection(E.malformedInput);
                ++result.frames;
                break;

            default:
                ++result.unknownChunks;
                break;
        }
        offset = end + (size & 1);
    }

    if (result.animated ? result.frames == 0 : !result.image.present)
        return WebpInspection(E.malformedInput);
    if (((flags & 32) != 0) != result.icc.present || ((flags & 8) != 0) != result.exif.present
        || ((flags & 4) != 0) != result.xmp.present
        || (!result.animated && result.bitstream == WebpBitstream.vp8
            && result.alphaDeclared != result.alpha.present))
        return WebpInspection(E.malformedInput);
    result.error = E.none;
    return result;
}
