import imageio;
import probe_vp8l;
import std.conv : to;
import std.datetime.stopwatch : StopWatch;
import std.file : read, write;
import std.path : buildPath;
import std.stdio : writefln;
import transport : ByteSink, MemorySink, MemorySource, WriteLimits, WriteResult, WriteValue;

private alias E = ImageReadError;
private alias W = ImageWriteError;
private alias F = ImageFormat;

private ubyte[] load(string corpus, string filename)
{
    return cast(ubyte[])read(buildPath(corpus, filename));
}

private final class ShortSink : ByteSink
{
    size_t calls;
    override WriteResult write(scope const(ubyte)[] bytes, WriteLimits limits) @safe
    {
        ++calls;
        return WriteResult.success(WriteValue(3));
    }
}

private void checkRead(string corpus, string name, uint width, uint height)
{
    auto encoded = load(corpus, name ~ ".webp");
    const result = readProbeVp8l(encoded);
    assert(result.error == E.none, name ~ ": " ~ result.error.to!string);
    encoded[] = 0; // Returned samples are independent of the encoded slice.
    const decoded = result.region;
    assert(decoded.info.width == width && decoded.info.height == height);
    assert(decoded.info.componentCount == 4 && decoded.info.rowStrideBytes == width * 4);
    assert(decoded.info.sampleFormat == SampleFormat.u8 && decoded.info.layout == PixelLayout.interleaved);
    assert(decoded.info.representation.alpha == AlphaInfo(MetadataState.known, AlphaSignal.unassociated, 3));
    assert(decoded.storage == PixelStorage.owned && !decoded.planes.length);
    assert(decoded.info.representation.samples.bitDepth == 8);
    assert(decoded.data == load(corpus, name ~ ".raw"), name);
}

private void checkContainers(string corpus)
{
    const lossless = load(corpus, "rgba.webp");
    const lossy = load(corpus, "lossy.webp");
    const alpha = load(corpus, "lossy-alpha.webp");
    auto metadata = load(corpus, "metadata.webp");
    const animation = load(corpus, "animation.webp");

    foreach (direction; [ImageIODirection.read, ImageIODirection.write])
    {
        const probe = probeImageFormat(new MemorySource(lossless), direction);
        assert(probe == FormatProbeResult(F.webp, FormatProbeStatus.unavailable));
        assert(!formatCapabilities(F.webp, direction).available);
    }
    assert(readImage(lossless).error == E.unsupportedFormat);
    assert(probeImageFormat(new MemorySource(lossless[0 .. 10])).status == FormatProbeStatus.truncated);
    auto info = inspectWebp(lossless);
    assert(info.complete && info.width == 37 && info.height == 17 && info.image.offset == 20
        && info.alphaDeclared && !info.extended && info.bitstream == WebpBitstream.vp8l);
    info = inspectWebp(lossy);
    assert(info.complete && info.width == 37 && info.height == 17
        && !info.alphaDeclared && !info.extended && info.bitstream == WebpBitstream.vp8);
    info = inspectWebp(alpha);
    assert(info.complete && info.extended && info.alphaDeclared && info.alpha.present
        && info.bitstream == WebpBitstream.vp8);
    info = inspectWebp(metadata);
    assert(info.complete && info.extended && !info.animated && info.bitstream == WebpBitstream.vp8l);
    assert(info.icc.present && info.exif.present && info.xmp.present);
    assert(metadata[info.icc.offset .. info.icc.offset + info.icc.length] == cast(const(ubyte)[])"profile envelope");
    assert(metadata[info.exif.offset .. info.exif.offset + 4] == cast(const(ubyte)[])"II*\0");
    assert(metadata[info.xmp.offset .. info.xmp.offset + 10] == cast(const(ubyte)[])"<x:xmpmeta");
    metadata[20] |= 0xc1; // Reserved flags are ignored by readers.
    metadata[21] = 1;
    assert(inspectWebp(metadata).complete);
    metadata[20] ^= 0x20;
    assert(inspectWebp(metadata).error == E.malformedInput); // ICC chunk without matching flag.
    info = inspectWebp(animation);
    assert(info.complete && info.extended && info.animated && info.frames == 2);
    assert(info.width == 37 && info.height == 17 && !info.image.present);
    assert(inspectWebp(animation, WebpInspectLimits(animation.length, 2)).error == E.sizeLimit);

    foreach (name; ["lossy", "lossy-alpha", "metadata", "animation", "indexed"])
        assert(readProbeVp8l(load(corpus, name ~ ".webp")).error == E.unsupportedRepresentation, name);
}

private void checkErrors(string corpus, size_t count, uint state)
{
    const original = load(corpus, "rgba.webp");
    foreach (length; 0 .. original.length)
        assert(inspectWebp(original[0 .. length]).error == E.truncatedInput);
    assert(inspectWebp(original, WebpInspectLimits(original.length - 1)).error == E.sizeLimit);

    auto changed = original.dup;
    changed[7] = 0xff;
    assert(inspectWebp(changed).error == E.truncatedInput);
    changed[] = original[];
    changed[24] |= 0x20; // Nonzero VP8L version.
    assert(inspectWebp(changed).error == E.malformedInput);
    changed[] = original[];
    changed[25] = 0x02; // Color cache flagged with invalid cache width 0.
    assert(readProbeVp8l(changed).error == E.malformedInput);
    changed[25] = 0x06; // Structurally valid one-bit cache outside experiment.
    assert(readProbeVp8l(changed).error == E.unsupportedRepresentation);
    changed[25] = 0x04; // Multiple prefix groups outside experiment.
    assert(readProbeVp8l(changed).error == E.unsupportedRepresentation);
    changed = load(corpus, "near.webp");
    changed[20] -= 2;  // Size stays valid once the enclosing RIFF length is adjusted.
    changed[4] -= 2;
    assert(readProbeVp8l(changed[0 .. $ - 2]).error == E.truncatedInput);
    assert(readProbeVp8l(load(corpus, "copy-before-start.webp")).error == E.malformedInput);
    changed = load(corpus, "indexed.webp");
    assert(changed[16] % 2 == 1 && changed[$ - 1] == 0);
    changed[$ - 1] = 1;
    assert(inspectWebp(changed).error == E.malformedInput);
    changed = original.dup;
    changed ~= cast(const(ubyte)[])"TEST\0\0\0\0";
    // The source length plus eight still fits without a carry at byte 4.
    changed[4] += 8;
    const unknown = inspectWebp(changed);
    assert(unknown.complete && unknown.unknownChunks == 1);
    assert(readProbeVp8l(changed).error == E.unsupportedRepresentation);

    ImageReadLimits limits;
    limits.maximumPixels = 37 * 17;
    limits.maximumOutputBytes = 37 * 17 * 4;
    limits.maximumEncodedBytes = original.length;
    limits.maximumScratchBytes = 0;
    assert(readProbeVp8l(original, limits).error == E.none);
    --limits.maximumOutputBytes;
    assert(readProbeVp8l(original, limits).error == E.sizeLimit);
    ++limits.maximumOutputBytes;
    --limits.maximumPixels;
    assert(readProbeVp8l(original, limits).error == E.sizeLimit);
    ++limits.maximumPixels;
    --limits.maximumEncodedBytes;
    assert(readProbeVp8l(original, limits).error == E.sizeLimit);
    ++limits.maximumEncodedBytes;

    // Fixed work and output budgets, with mutations over both framing and compressed bytes.
    size_t decoded, rejected;
    changed = original.dup;
    foreach (iteration; 0 .. count)
    {
        state = state * 1664525 + 1013904223;
        const index = (state >> 8) % changed.length;
        changed[index] ^= cast(ubyte)(1U << (state & 7));
        const result = readProbeVp8l(changed, limits);
        if (result.error == E.none)
        {
            assert(result.region.data.length <= limits.maximumOutputBytes);
            ++decoded;
        }
        else
        {
            assert(result.region.data.length == 0);
            ++rejected;
        }
        changed[index] = original[index];
    }
    assert(decoded && rejected);
    writefln("seeded VP8L mutations %s, decoded %s, rejected %s", count, decoded, rejected);
}

private void checkWrite(string corpus, string path)
{
    enum width = 37, height = 17, row = width * 4, stride = row + 7;
    foreach (name, suffix; ["rgba": "", "opaque": ".opaque", "transparent": ".transparent"])
    {
        const raw = load(corpus, name ~ ".raw");
        auto padded = new ubyte[stride * (height - 1) + row];
        padded[] = 0xe9;
        foreach (y; 0 .. height)
            padded[y * stride .. y * stride + row] = raw[y * row .. (y + 1) * row];
        auto sink = new MemorySink;
        const result = writeProbeVp8l(sink, width, height, padded, stride);
        assert(result.complete && result.bytesWritten == sink.data.length, name);
        const info = inspectWebp(sink.data);
        assert(info.complete && info.alphaDeclared == (name != "opaque") && !info.extended);
        assert(readProbeVp8l(sink.data).region.data == raw, name);
        write(path ~ suffix, sink.data);

        ImageWriteOptions options;
        options.maximumOutputBytes = result.bytesWritten;
        options.maximumScratchBytes = 0;
        auto exact = new MemorySink;
        assert(writeProbeVp8l(exact, width, height, padded, stride, options).complete);
        assert(exact.data == sink.data);
        --options.maximumOutputBytes;
        auto emptySink = new MemorySink;
        assert(writeProbeVp8l(emptySink, width, height, padded, stride, options).error == W.outputLimitExceeded);
        assert(writeProbeVp8l(emptySink, width, height, padded[0 .. $ - 1], stride).error == W.truncatedInput);
        assert(writeProbeVp8l(emptySink, width, height, padded, row - 1).error == W.truncatedInput);
        assert(writeProbeVp8l(emptySink, 16385, 1, padded, stride).error == W.invalidDimensions);
        assert(!emptySink.data.length);
        auto shortSink = new ShortSink;
        const shortWrite = writeProbeVp8l(shortSink, width, height, padded, stride);
        assert(shortWrite.error == W.sinkFailure && shortWrite.bytesWritten == 3 && shortSink.calls == 1);
    }
    const gradient = load(corpus, "gradient.raw");
    auto sink = new MemorySink;
    assert(writeProbeVp8l(sink, 257, 193, gradient, 257 * 4).complete);
    assert(readProbeVp8l(sink.data).region.data == gradient);
    write(path ~ ".gradient", sink.data);
}

private void measure(string corpus, string workload)
{
    enum width = 257, height = 193, repetitions = 24;
    const raw = load(corpus, "bench.raw");
    const encoded = load(corpus, "bench.webp");
    size_t bytes, checksum;
    StopWatch watch;
    if (workload == "vp8l-write")
    {
        auto warm = new MemorySink;
        assert(writeProbeVp8l(warm, width, height, raw, width * 4).complete);
        assert(readProbeVp8l(warm.data).region.data == raw);
        watch.start();
        foreach (i; 0 .. repetitions)
        {
            auto sink = new MemorySink;
            const result = writeProbeVp8l(sink, width, height, raw, width * 4);
            assert(result.complete);
            bytes = result.bytesWritten;
            checksum += sink.data[26 + i];
        }
    }
    else if (workload == "vp8l-read")
    {
        assert(readProbeVp8l(encoded).region.data == raw);
        watch.start();
        foreach (i; 0 .. repetitions)
        {
            const result = readProbeVp8l(encoded);
            assert(result.error == E.none);
            bytes = result.region.data.length;
            checksum += result.region.data[i];
        }
    }
    else
    {
        assert(workload == "inspect" && inspectWebp(encoded).complete);
        watch.start();
        foreach (i; 0 .. repetitions)
        {
            const info = inspectWebp(encoded);
            assert(info.complete);
            bytes = info.image.length;
            checksum += info.width;
        }
    }
    watch.stop();
    writefln("workload=%s iterations=%s elapsed_ns=%s bytes=%s checksum=%s",
        workload, repetitions, watch.peek.total!"nsecs", bytes, checksum);
}

int main(string[] args)
{
    if (args.length == 6 && args[1] == "check")
    {
        checkContainers(args[2]);
        checkRead(args[2], "rgba", 37, 17);
        checkRead(args[2], "green", 37, 17);
        checkRead(args[2], "bench", 257, 193);
        checkRead(args[2], "near", 5, 2);
        checkRead(args[2], "linear", 5, 2);
        checkErrors(args[2], to!size_t(args[3]), to!uint(args[4]));
        checkWrite(args[2], args[5]);
    }
    else if (args.length == 4 && args[1] == "measure")
        measure(args[2], args[3]);
    else
        return 2;
    return 0;
}
