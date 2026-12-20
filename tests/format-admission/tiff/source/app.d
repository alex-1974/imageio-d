import imageio;
import std.conv : to;
import std.datetime.stopwatch : StopWatch;
import std.file : read, write;
import std.path : buildPath;
import std.stdio : writefln;
import transport : ByteSink, MemorySink, MemorySource, WriteError, WriteFailure,
    WriteLimits, WriteResult;

private final class PrefixSink : ByteSink
{
    override WriteResult write(scope const(ubyte)[] bytes, WriteLimits limits) @safe
    {
        assert(bytes.length >= 4);
        return WriteResult.failure(WriteFailure(WriteError.destinationFailure, 4));
    }
}

private ubyte[] load(string path)
{
    return cast(ubyte[])read(path);
}

private ImageEncodeOptions stripOptions(uint rows) @safe
{
    ImageEncodeOptions options;
    options.tiff.rowsPerStrip = rows;
    return options;
}

private void check(string corpus, size_t cases, uint initialState, string encodedPath)
{
    const request = ImageEncodeRequest(ImageFormat.tiff, 13, 11);
    auto encoded = load(buildPath(corpus, "gray.tif"));
    const pixels = load(buildPath(corpus, "gray.raw"));
    const decoded = readImage(encoded);
    assert(decoded.complete && decoded.inspection.format == ImageFormat.tiff);
    assert(decoded.region.info.width == 13 && decoded.region.info.height == 11);
    assert(decoded.region.data == pixels && decoded.cost.blocksDecoded == 3);
    encoded[] = 0;
    assert(decoded.region.data == pixels); // Owned across changes to the input.
    const seed = load(buildPath(corpus, "gray.tif"));

    foreach (index, name; ["truncated", "malformed", "unsupported", "oversized"])
    {
        const expected = [ImageReadError.truncatedInput, ImageReadError.malformedInput,
            ImageReadError.unsupportedRepresentation, ImageReadError.sizeLimit][index];
        const failed = readImage(load(buildPath(corpus, name ~ ".tif")));
        assert(failed.error == expected && failed.region.data.length == 0, name);
        writefln("%s -> %s", name, failed.error);
    }

    const limits = ImageReadLimits(maximumEncodedBytes: 4096,
        maximumScratchBytes: 65536, maximumOutputBytes: 4096, maximumPixels: 4096);
    const limited = readImage(seed, ImageReadLimits(maximumOutputBytes: pixels.length - 1));
    assert(limited.error == ImageReadError.sizeLimit && limited.region.data.length == 0);
    writefln("undersized output budget -> %s", limited.error);

    // Exercise every strict prefix and a seeded set of single-byte changes.
    foreach (length; 0 .. seed.length)
    {
        const result = readImage(seed[0 .. length], limits);
        assert(!result.complete && result.region.data.length == 0 && result.region.planes.length == 0);
    }
    uint state = initialState;
    auto input = seed.dup;
    size_t accepted;
    foreach (iteration; 0 .. cases)
    {
        input[] = seed[];
        state = state * 1664525U + 1013904223U;
        const index = (state >> 8) % input.length;
        input[index] ^= cast(ubyte)(1U << (state >> 29));
        const result = readImage(input, limits);
        if (result.complete)
        {
            ++accepted;
            assert(result.region.data.length <= limits.maximumOutputBytes);
            assert(result.region.data.length == result.cost.outputBytes);
            assert(result.cost.encodedBytes <= limits.maximumEncodedBytes);
        }
        else
            assert(result.region.data.length == 0 && result.region.planes.length == 0);
    }
    writefln("prefixes=%s generated_cases=%s seed=%s accepted=%s rejected=%s",
        seed.length, cases, initialState, accepted, cases - accepted);

    auto options = stripOptions(4);
    auto sink = new MemorySink;
    const written = writeImage(sink, request, pixels, 13, options);
    assert(written.complete && written.bytesWritten == sink.data.length);
    write(encodedPath, sink.data);
    const partial = writeImage(new PrefixSink, request, pixels, 13, options);
    assert(partial.error == ImageWriteError.sinkFailure && partial.bytesWritten == 4);
    options.sharedOptions.maximumOutputBytes = written.bytesWritten - 1;
    auto budgetSink = new MemorySink;
    const rejected = writeImage(budgetSink, request, pixels, 13, options);
    assert(rejected.error == ImageWriteError.outputLimitExceeded && budgetSink.data.length == 0);
    writefln("partial sink -> %s (%s bytes), output budget -> %s", partial.error,
        partial.bytesWritten, rejected.error);
}

private void measure(string corpus, string workload)
{
    enum width = 1025, height = 769, repetitions = 24;
    const window = ImageWindow(19, 61, 129, 70);
    const request = ImageEncodeRequest(ImageFormat.tiff, width, height);
    const pixels = load(buildPath(corpus, "benchmark.raw"));
    const options = stripOptions(32);
    ImageReadCost cost;
    size_t writtenBytes;
    ulong checksum;
    StopWatch watch;

    if (workload == "write")
    {
        auto warm = new MemorySink;
        assert(writeImage(warm, request, pixels, width, options).complete);
        watch.start();
        foreach (iteration; 0 .. repetitions)
        {
            auto sink = new MemorySink;
            const result = writeImage(sink, request, pixels, width, options);
            assert(result.complete && result.bytesWritten == sink.data.length);
            writtenBytes = result.bytesWritten;
            checksum += sink.data[$ - 1];
        }
    }
    else
    {
        assert(workload == "read" || workload == "window");
        auto source = new MemorySource(load(buildPath(corpus, "benchmark.tif")));
        auto warm = workload == "window" ? readImageRegion(source, window) : readImage(source);
        assert(warm.complete);
        if (workload == "window")
        {
            assert(warm.cost.blocksDecoded == 4 && warm.cost.outputBytes == window.width * window.height);
            foreach (row; 0 .. window.height)
            {
                const start = (window.y + row) * width + window.x;
                assert(warm.region.data[row * window.width .. (row + 1) * window.width]
                    == pixels[start .. start + window.width]);
            }
        }
        else
            assert(warm.region.data == pixels);
        watch.start();
        foreach (iteration; 0 .. repetitions)
        {
            auto result = workload == "window" ? readImageRegion(source, window) : readImage(source);
            assert(result.complete);
            cost = result.cost;
            checksum += result.region.data[$ - 1];
        }
    }

    writefln("workload=%s iterations=%s elapsed_ns=%s checksum=%s", workload, repetitions,
        watch.peek.total!"nsecs", checksum);
    if (workload == "write")
        writefln("input_samples_bytes=%s encoded_output_bytes=%s", pixels.length, writtenBytes);
    else
    {
        writefln("encoded_read_bytes=%s decoded_block_bytes=%s returned_bytes=%s blocks=%s",
            cost.encodedBytes, cost.decodedBytes, cost.outputBytes, cost.blocksDecoded);
        writefln("read_amplification=%.3f decode_amplification=%.3f",
            cast(double)cost.encodedBytes / cost.outputBytes,
            cast(double)cost.decodedBytes / cost.outputBytes);
    }
}

int main(string[] args)
{
    if (args.length == 6 && args[1] == "check")
        check(args[2], to!size_t(args[3]), to!uint(args[4]), args[5]);
    else if (args.length == 4 && args[1] == "measure")
        measure(args[2], args[3]);
    else
        return 2;
    return 0;
}
