/** Experimental VP8L subset. Compiled only by the format admission consumer. */
module probe_vp8l;

import compression.bitstream : BitReader;
import compression.core : DecodeStatus, ErrorCode;
import compression.huffman : HuffmanTable;
import imageio;
import transport : ByteSink;

private alias E = ImageReadError;
private alias W = ImageWriteError;

private struct Prefix
{
    HuffmanTable!9 table;
    int singleton = -1;

    bool build(scope const(ubyte)[] lengths) @safe
    {
        foreach (index, length; lengths)
        {
            if (length == 0)
                continue;
            if (singleton >= 0)
            {
                singleton = -1;
                return table.build(lengths) == ErrorCode.none;
            }
            if (length != 1)
                return table.build(lengths) == ErrorCode.none;
            singleton = cast(int)index;
        }
        return singleton >= 0;
    }
}

private struct Reader
{
    BitReader bits;
    size_t cursor;
    E error;

    uint take(scope const(ubyte)[] input, uint count) @safe
    {
        if (error != E.none)
            return 0;
        const result = bits.read(input, cursor, count, true);
        if (result.status == DecodeStatus.done)
            return result.value;
        error = E.truncatedInput;
        return 0;
    }

    uint symbol(scope const(ubyte)[] input, scope ref const Prefix tree) @safe
    {
        if (error != E.none)
            return 0;
        if (tree.singleton >= 0)
            return cast(uint)tree.singleton;
        const result = tree.table.decode(bits, input, cursor, true);
        if (result.status == DecodeStatus.done)
            return result.symbol;
        error = result.error == ErrorCode.truncatedInput ? E.truncatedInput : E.malformedInput;
        return 0;
    }
}

private immutable ubyte[19] lengthOrder =
    [17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15];

private E readPrefix(scope const(ubyte)[] input, ref Reader reader, uint alphabet,
    out Prefix tree) @safe
{
    ubyte[280] lengths;
    if (reader.take(input, 1))
    {
        const second = reader.take(input, 1);
        const first = reader.take(input, reader.take(input, 1) ? 8 : 1);
        const other = second ? reader.take(input, 8) : 0;
        if (reader.error != E.none)
            return reader.error;
        if (first >= alphabet || other >= alphabet)
            return E.malformedInput;
        lengths[first] = 1;
        if (second)
            lengths[other] = 1;
    }
    else
    {
        ubyte[19] lengthWidths;
        const count = 4 + reader.take(input, 4);
        foreach (i; 0 .. count)
            lengthWidths[lengthOrder[i]] = cast(ubyte)reader.take(input, 3);
        if (reader.error != E.none)
            return reader.error;
        Prefix lengthTree;
        if (!lengthTree.build(lengthWidths[]))
            return E.malformedInput;
        uint tokens = alphabet;
        if (reader.take(input, 1))
            tokens = 2 + reader.take(input, 2 + 2 * reader.take(input, 3));
        if (tokens > alphabet)
            return E.malformedInput;
        ubyte previous = 8;
        uint index;
        foreach (i; 0 .. tokens)
        {
            if (index == alphabet || reader.error != E.none)
                break;
            const symbol = reader.symbol(input, lengthTree);
            if (symbol < 16)
            {
                lengths[index++] = cast(ubyte)symbol;
                if (symbol)
                    previous = cast(ubyte)symbol;
            }
            else
            {
                const repeat = symbol == 16 ? 3 + reader.take(input, 2)
                    : symbol == 17 ? 3 + reader.take(input, 3) : 11 + reader.take(input, 7);
                if (repeat > alphabet - index)
                    return E.malformedInput;
                lengths[index .. index + repeat] = symbol == 16 ? previous : 0;
                index += repeat;
            }
        }
    }
    if (reader.error != E.none)
        return reader.error;
    return tree.build(lengths[0 .. alphabet]) ? E.none : E.malformedInput;
}

private uint prefixValue(scope const(ubyte)[] input, ref Reader reader, uint code) @safe
{
    if (code < 4)
        return code + 1;
    const extra = (code - 2) / 2;
    return ((2 + (code & 1)) << extra) + reader.take(input, extra) + 1;
}

// RFC 9649, Figure 20. Each pair is the signed x and nonnegative y distance.
private immutable byte[2][120] nearby = [
    [0,1], [1,0], [1,1], [-1,1], [0,2], [2,0], [1,2], [-1,2], [2,1], [-2,1],
    [2,2], [-2,2], [0,3], [3,0], [1,3], [-1,3], [3,1], [-3,1], [2,3], [-2,3],
    [3,2], [-3,2], [0,4], [4,0], [1,4], [-1,4], [4,1], [-4,1], [3,3], [-3,3],
    [2,4], [-2,4], [4,2], [-4,2], [0,5], [3,4], [-3,4], [4,3], [-4,3], [5,0],
    [1,5], [-1,5], [5,1], [-5,1], [2,5], [-2,5], [5,2], [-5,2], [4,4], [-4,4],
    [3,5], [-3,5], [5,3], [-5,3], [0,6], [6,0], [1,6], [-1,6], [6,1], [-6,1],
    [2,6], [-2,6], [6,2], [-6,2], [4,5], [-4,5], [5,4], [-5,4], [3,6], [-3,6],
    [6,3], [-6,3], [0,7], [7,0], [1,7], [-1,7], [5,5], [-5,5], [7,1], [-7,1],
    [4,6], [-4,6], [6,4], [-6,4], [2,7], [-2,7], [7,2], [-7,2], [3,7], [-3,7],
    [7,3], [-7,3], [5,6], [-5,6], [6,5], [-6,5], [8,0], [4,7], [-4,7], [7,4],
    [-7,4], [8,1], [8,2], [6,6], [-6,6], [8,3], [5,7], [-5,7], [7,5], [-7,5],
    [8,4], [6,7], [-6,7], [7,6], [-7,6], [8,5], [7,7], [-7,7], [8,6], [8,7],
];

private uint distance(uint code, uint width) @safe
{
    if (code > nearby.length)
        return code - cast(uint)nearby.length;
    const offset = nearby[code - 1];
    const value = offset[0] + offset[1] * cast(int)width;
    return value < 1 ? 1 : cast(uint)value;
}

struct ProbeRead
{
    ImageReadError error;
    ImageRegion region;
}

ProbeRead readProbeVp8l(scope const(ubyte)[] encoded, ImageReadLimits limits = ImageReadLimits.init)
@safe
{
    const info = inspectWebp(encoded, WebpInspectLimits(limits.maximumEncodedBytes));
    if (!info.complete)
        return ProbeRead(info.error);
    if (info.bitstream != WebpBitstream.vp8l || info.extended || info.unknownChunks)
        return ProbeRead(E.unsupportedRepresentation);
    const pixels = cast(size_t)info.width * info.height;
    if (pixels > limits.maximumPixels || pixels > limits.maximumOutputBytes / 4)
        return ProbeRead(E.sizeLimit);

    const stream = encoded[info.image.offset + 5 .. info.image.offset + info.image.length];
    Reader reader;
    bool subtractGreen;
    if (reader.take(stream, 1))
    {
        const transform = reader.take(stream, 2);
        if (reader.error != E.none)
            return ProbeRead(reader.error);
        if (transform != 2)
            return ProbeRead(E.unsupportedRepresentation);
        subtractGreen = true;
        if (reader.take(stream, 1))
            return ProbeRead(E.unsupportedRepresentation);
    }
    if (reader.take(stream, 1))
    {
        const cacheBits = reader.take(stream, 4);
        if (reader.error != E.none)
            return ProbeRead(reader.error);
        return ProbeRead(cacheBits >= 1 && cacheBits <= 11 ? E.unsupportedRepresentation : E.malformedInput);
    }
    if (reader.take(stream, 1))
        return ProbeRead(E.unsupportedRepresentation);
    if (reader.error != E.none)
        return ProbeRead(reader.error);

    Prefix[5] trees;
    immutable uint[5] alphabets = [280, 256, 256, 256, 40];
    foreach (index, alphabet; alphabets)
    {
        const error = readPrefix(stream, reader, alphabet, trees[index]);
        if (error != E.none)
            return ProbeRead(error);
    }

    auto rgba = new ubyte[pixels * 4];
    for (size_t written; written < pixels;)
    {
        const green = reader.symbol(stream, trees[0]);
        if (green < 256)
        {
            const red = reader.symbol(stream, trees[1]);
            const blue = reader.symbol(stream, trees[2]);
            const alpha = reader.symbol(stream, trees[3]);
            if (reader.error != E.none)
                return ProbeRead(reader.error);
            const add = subtractGreen ? green : 0;
            rgba[written * 4] = cast(ubyte)(red + add);
            rgba[written * 4 + 1] = cast(ubyte)green;
            rgba[written * 4 + 2] = cast(ubyte)(blue + add);
            rgba[written * 4 + 3] = cast(ubyte)alpha;
            ++written;
        }
        else
        {
            const length = prefixValue(stream, reader, green - 256);
            const code = reader.symbol(stream, trees[4]);
            const back = distance(prefixValue(stream, reader, code), info.width);
            if (reader.error != E.none)
                return ProbeRead(reader.error);
            if (back > written || length > pixels - written)
                return ProbeRead(E.malformedInput);
            foreach (i; written .. written + length)
                rgba[i * 4 .. i * 4 + 4] = rgba[(i - back) * 4 .. (i - back) * 4 + 4];
            written += length;
        }
    }
    auto region = ImageRegion();
    region.data = rgba;
    region.storage = PixelStorage.owned;
    region.info = ImageRegionInfo(info.width, info.height, 4, SampleFormat.u8, PixelLayout.interleaved,
        info.width * 4, 4, 0, SourceModel.rgb);
    region.info.representation.samples = SampleRepresentation(SampleNumericType.unsignedInteger, 8,
        SamplePacking.byteAligned, ByteOrder.notApplicable, MetadataState.known);
    region.info.representation.palette = MetadataState.absent;
    region.info.representation.alpha = AlphaInfo(MetadataState.known, AlphaSignal.unassociated, 3);
    return ProbeRead(E.none, region);
}

private struct BitOutput
{
    size_t cursor;
    uint buffer, pending;

    void put(scope ubyte[] output, uint value, uint count) @safe
    {
        buffer |= value << pending;
        pending += count;
        while (pending >= 8)
        {
            output[cursor++] = cast(ubyte)buffer;
            buffer >>= 8;
            pending -= 8;
        }
    }

    void finish(scope ubyte[] output) @safe
    {
        if (pending)
            put(output, 0, 8 - pending);
    }
}

private void writeSingleton(ref BitOutput bits, scope ubyte[] outBytes, ubyte value) @safe
{
    bits.put(outBytes, 1, 1);
    bits.put(outBytes, 0, 1);
    bits.put(outBytes, value > 1, 1);
    bits.put(outBytes, value, value > 1 ? 8 : 1);
}

private void writeLiteralTree(ref BitOutput bits, scope ubyte[] outBytes) @safe
{
    // One code-length symbol (8), used exactly 256 times with zero-bit codes.
    bits.put(outBytes, 0, 1);
    bits.put(outBytes, 8, 4); // First twelve entries of lengthOrder, ending at symbol 8.
    foreach (index; 0 .. 12)
        bits.put(outBytes, index == 11, 3);
    bits.put(outBytes, 1, 1);
    bits.put(outBytes, 3, 3); // Eight bits for the number of entries minus two.
    bits.put(outBytes, 254, 8);
}

private uint reversed(ubyte value) @safe
{
    uint bits = ((value & 0x0fU) << 4) | (value >> 4);
    bits = ((bits & 0x33U) << 2) | ((bits & 0xccU) >> 2);
    return ((bits & 0x55U) << 1) | ((bits & 0xaaU) >> 1);
}

private void write32(scope ubyte[] output, uint value) @safe
{
    foreach (index; 0 .. 4)
        output[index] = cast(ubyte)(value >> (index * 8));
}

ImageWriteResult writeProbeVp8l(ByteSink sink, uint width, uint height, scope const(ubyte)[] rgba,
    size_t stride, ImageWriteOptions options = ImageWriteOptions.init) @safe
{
    if (!width || !height || width > 16384 || height > 16384)
        return ImageWriteResult(W.invalidDimensions);
    const rowBytes = width * 4;
    if (stride < rowBytes || rgba.length < rowBytes || height - 1 > (rgba.length - rowBytes) / stride)
        return ImageWriteResult(W.truncatedInput);
    if (sink is null)
        return ImageWriteResult(W.sinkFailure);
    const pixels = cast(ulong)width * height;
    if (pixels * 3 + 25 > options.maximumOutputBytes)
        return ImageWriteResult(W.outputLimitExceeded);

    const firstAlpha = rgba[3];
    bool constantAlpha = true;
    foreach (y; 0 .. height)
    {
        const row = rgba[y * stride .. y * stride + rowBytes];
        foreach (x; 0 .. width)
            constantAlpha = constantAlpha && row[x * 4 + 3] == firstAlpha;
        if (!constantAlpha)
            break;
    }

    BitOutput bits;
    ubyte[64] prefix;
    bits.put(prefix[], 0, 3); // No transform, color cache, or multiple prefix groups.
    foreach (channel; 0 .. 3)
        writeLiteralTree(bits, prefix[]);
    if (constantAlpha)
        writeSingleton(bits, prefix[], firstAlpha);
    else
        writeLiteralTree(bits, prefix[]);
    writeSingleton(bits, prefix[], 0); // Unused distance table.

    const body = 5 + (bits.cursor * 8 + bits.pending + pixels * (constantAlpha ? 24 : 32) + 7) / 8;
    const total = 20 + body + (body & 1);
    if (total > options.maximumOutputBytes || total - 8 > uint.max)
        return ImageWriteResult(W.outputLimitExceeded);
    auto output = new ubyte[cast(size_t)total];
    output[0 .. 4] = cast(const(ubyte)[])"RIFF";
    write32(output[4 .. 8], cast(uint)(total - 8));
    output[8 .. 16] = cast(const(ubyte)[])"WEBPVP8L";
    write32(output[16 .. 20], cast(uint)body);
    output[20] = 0x2f;
    const alphaHint = !constantAlpha || firstAlpha != 255;
    write32(output[21 .. 25], (width - 1) | ((height - 1) << 14) | (cast(uint)alphaHint << 28));
    auto stream = output[25 .. 20 + cast(size_t)body];
    stream[0 .. bits.cursor] = prefix[0 .. bits.cursor];
    foreach (y; 0 .. height)
    {
        const row = rgba[y * stride .. y * stride + rowBytes];
        foreach (x; 0 .. width)
        {
            const pixel = row[x * 4 .. x * 4 + 4];
            bits.put(stream, reversed(pixel[1]), 8);
            bits.put(stream, reversed(pixel[0]), 8);
            bits.put(stream, reversed(pixel[2]), 8);
            if (!constantAlpha)
                bits.put(stream, reversed(pixel[3]), 8);
        }
    }
    bits.finish(stream);
    assert(bits.cursor == stream.length);
    auto written = sink.write(output);
    if (written.hasError)
        return mapSinkFailure(written.error().bytesWritten, written.error().kind);
    if (written.value().bytesWritten != output.length)
        return ImageWriteResult(W.sinkFailure, written.value().bytesWritten);
    return ImageWriteResult(W.none, output.length);
}
