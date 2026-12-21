import imageio;
import std.conv : to;
import std.datetime.stopwatch : StopWatch;
import std.file : read, write;
import std.path : buildPath, dirName;
import std.stdio : writefln;
import transport : ByteSink, MemorySink, MemorySource, SourceReader, WriteLimits,
    WriteResult, WriteValue;

private alias F = ImageFormat;
private alias V = FormatVariant;
private alias R = ImageReadError;
private alias W = ImageWriteError;
private enum width = 13, height = 6;

private struct NetpbmCase
{
    string name;
    string extension;
    V variant;
    ushort maximum;
    ubyte depth;
    ubyte components;
}

private immutable NetpbmCase[] netpbmCases = [
    NetpbmCase("bitmap", ".pbm", V.netpbmP4, 1, 1, 1),
    NetpbmCase("gray8", ".pgm", V.netpbmP5, 55, 8, 1),
    NetpbmCase("gray16", ".pgm", V.netpbmP5, 256, 16, 1),
    NetpbmCase("rgb8", ".ppm", V.netpbmP6, 255, 8, 3),
    NetpbmCase("rgb16", ".ppm", V.netpbmP6, 1023, 16, 3),
    NetpbmCase("rgb16full", ".ppm", V.netpbmP6, 65535, 16, 3),
];

private final class ShortSink : ByteSink
{
    override WriteResult write(scope const(ubyte)[] bytes, WriteLimits limits) @safe
    {
        assert(bytes.length > 4);
        return WriteResult.success(WriteValue(4));
    }
}

private ubyte[] load(string path)
{
    return cast(ubyte[])read(path);
}

private size_t rowSize(size_t columns, ubyte depth, ubyte components)
{
    return depth == 1 ? (columns + 7) / 8 : columns * (depth / 8) * components;
}

private void checkRegion(ImageReadOutcome decoded, scope const(ubyte)[] raw,
    size_t fullWidth, ubyte depth, ubyte components, ImageWindow window)
{
    assert(decoded.complete);
    assert(decoded.region.storage == PixelStorage.owned && decoded.region.planes.length == 0);
    assert(decoded.region.originX == window.x && decoded.region.originY == window.y);
    assert(decoded.region.info.width == window.width && decoded.region.info.height == window.height);
    assert(decoded.region.info.componentCount == components);
    assert(decoded.region.info.sampleFormat == (depth == 16 ? SampleFormat.u16 : SampleFormat.u8));
    assert(decoded.region.info.layout == PixelLayout.interleaved);
    assert(decoded.region.info.sourceModel == (components == 1 ? SourceModel.gray : SourceModel.rgb));
    assert(decoded.region.info.representation.samples == SampleRepresentation(
        SampleNumericType.unsignedInteger, depth,
        depth == 1 ? SamplePacking.mostSignificantBitsFirst : SamplePacking.byteAligned,
        depth == 16 ? ByteOrder.bigEndian : ByteOrder.notApplicable, MetadataState.known));
    const stride = rowSize(window.width, depth, components);
    const fullStride = rowSize(fullWidth, depth, components);
    assert(decoded.region.info.rowStrideBytes == stride);
    assert(decoded.region.data.length == stride * window.height);
    assert(decoded.cost.outputBytes == decoded.region.data.length);
    foreach (y; 0 .. window.height)
    {
        const outputRow = decoded.region.data[y * stride .. (y + 1) * stride];
        const rawStart = (window.y + y) * fullStride;
        if (depth == 1)
        {
            foreach (x; 0 .. window.width)
            {
                const expectedX = window.x + x;
                const actual = outputRow[x / 8] >> (7 - x % 8) & 1;
                const expected = raw[rawStart + expectedX / 8] >> (7 - expectedX % 8) & 1;
                assert(actual == expected);
            }
            if (window.width % 8 != 0)
                assert((outputRow[$ - 1] & (0xff >> (window.width % 8))) == 0);
        }
        else
        {
            const start = rawStart + window.x * components * (depth / 8);
            assert(outputRow == raw[start .. start + stride]);
        }
    }
}

private void checkWrite(ImageEncodeRequest request, ImageEncodeOptions options,
    scope const(ubyte)[] raw, string path)
{
    const compact = rowSize(width, request.bitDepth, request.components);
    const stride = compact + 3;
    auto padded = new ubyte[stride * (height - 1) + compact];
    padded[] = 0xff;
    foreach (y; 0 .. height)
    {
        padded[y * stride .. y * stride + compact] = raw[y * compact .. (y + 1) * compact];
        if (request.bitDepth == 1)
            padded[y * stride + compact - 1] |= 7;
    }

    auto sink = new MemorySink;
    auto written = writeImage(sink, request, padded, stride, options);
    assert(written.complete && written.bytesWritten == sink.data.length);
    assert(readImage(sink.data).region.data == raw);

    options.sharedOptions.maximumOutputBytes = written.bytesWritten;
    options.sharedOptions.maximumScratchBytes = 0;
    assert(writeImageFile(path, request, padded, stride, options).complete);
    assert(load(path) == sink.data);
    auto shortWrite = writeImage(new ShortSink, request, padded, stride, options);
    assert(shortWrite.error == W.sinkFailure && shortWrite.bytesWritten == 4);

    auto empty = new MemorySink;
    --options.sharedOptions.maximumOutputBytes;
    assert(writeImage(empty, request, padded, stride, options).error == W.outputLimitExceeded);
    assert(writeImageFile(path, request, padded, stride, options).error == W.outputLimitExceeded);
    assert(load(path) == sink.data);
    ++options.sharedOptions.maximumOutputBytes;
    assert(writeImage(empty, request, padded[0 .. $ - 1], stride, options).error == W.truncatedInput);
    assert(writeImage(empty, request, padded, compact - 1, options).error == W.invalidDimensions);
    auto invalid = request;
    invalid.width = 0;
    assert(writeImage(empty, invalid, padded, stride, options).error == W.invalidDimensions);
    invalid = request;
    invalid.bitDepth = 32;
    assert(writeImage(empty, invalid, padded, stride, options).error == W.unsupportedRepresentation);
    if (request.format == F.netpbm && request.bitDepth == 16)
    {
        invalid = request;
        invalid.byteOrder = ByteOrder.littleEndian;
        assert(writeImage(empty, invalid, padded, stride, options).error == W.unsupportedRepresentation);
    }

    options.hasUnmappedMetadata = true;
    assert(writeImage(empty, request, padded, stride, options).error == W.metadataRejected);
    assert(!empty.data.length);
    options.sharedOptions.metadata = MetadataPolicy.allowLoss;
    assert(writeImage(empty, request, padded, stride, options).metadata == MetadataDisposition.discarded);
    writefln("%s encoded=%s bytes; exact samples and limits verified", path, written.bytesWritten);
}

private void checkRead(F format, ubyte[] encoded, scope const(ubyte)[] raw, ubyte depth, ubyte components)
{
    const window = ImageWindow(3, 2, 9, 3);
    const cropBytes = rowSize(window.width, depth, components) * window.height;
    const pixels = format == F.qoi ? width * height : window.width * window.height;
    auto limits = ImageReadLimits(encoded.length, 0, cropBytes, pixels);
    auto cropped = readImageRegion(encoded, window, limits);
    checkRegion(cropped, raw, width, depth, components, window);
    assert(cropped.cost.encodedBytes == encoded.length);
    assert(cropped.cost.path == (format == F.qoi ? ImageReadPath.qoiScan : ImageReadPath.rasterRows));
    assert(cropped.cost.decodedBytes == (format == F.qoi ? raw.length : cropBytes));
    assert(readImage(format, encoded, limits).error == R.sizeLimit);
    --limits.maximumEncodedBytes;
    assert(inspectImage(format, encoded, limits).error == R.sizeLimit);
    ++limits.maximumEncodedBytes;
    --limits.maximumOutputBytes;
    assert(readImageRegion(format, encoded, window, limits).error == R.sizeLimit);
    ++limits.maximumOutputBytes;
    --limits.maximumPixels;
    assert(readImageRegion(format, encoded, window, limits).error == R.sizeLimit);
    assert(readImageRegion(format, encoded, ImageWindow(size_t.max, 0, 1, 1)).error == R.invalidRegion);
    auto decoded = readImage(format, encoded);
    checkRegion(decoded, raw, width, depth, components, ImageWindow(0, 0, width, height));
    encoded[] = 0;
    assert(decoded.region.data == raw);
    checkRegion(cropped, raw, width, depth, components, window);
}

private void checkInvalid(string corpus)
{
    const string[][R] invalid = [
        R.truncatedInput: ["short.ppm", "short-comment.pgm", "huge.ppm", "huge.qoi",
            "short-rgba.qoi", "short-luma.qoi"],
        R.malformedInput: ["bad-number.ppm", "overflow.ppm", "bad-maxval.pgm", "bad-sample8.pgm",
            "bad-sample16.ppm", "bad-channel.qoi", "bad-space.qoi", "zero-dimension.qoi",
            "bad-footer.qoi", "trailing.qoi", "long-run.qoi"],
        R.unsupportedRepresentation: ["plain.pbm", "plain.pgm", "plain.ppm", "pam.pam", "trailing.pbm"],
    ];
    foreach (kind, names; invalid)
        foreach (name; names)
        {
            const result = readImage(load(buildPath(corpus, name)));
            assert(result.error == kind, name ~ " returned " ~ result.error.to!string);
            assert(result.region.data.length == 0 && result.region.planes.length == 0);
            writefln("%s -> %s", name, kind);
        }
}

private void checkGenerated(F format, string path, size_t cases, uint seed)
{
    const original = load(path);
    const limits = ImageReadLimits(4096, 0, 4096, 4096);
    foreach (length; 0 .. original.length)
    {
        const outcome = readImage(format, original[0 .. length], limits);
        assert(!outcome.complete && !outcome.region.data.length);
    }
    auto input = original.dup;
    uint state = seed;
    size_t accepted;
    foreach (iteration; 0 .. cases)
    {
        input[] = original[];
        state = state * 1664525U + 1013904223U;
        input[(state >> 8) % input.length] ^= cast(ubyte)(1U << (state >> 29));
        const outcome = readImage(format, input, limits);
        if (outcome.complete)
        {
            ++accepted;
            assert(outcome.region.info.width * outcome.region.info.height <= limits.maximumPixels);
            assert(outcome.region.data.length <= limits.maximumOutputBytes);
            assert(outcome.cost.encodedBytes == input.length);
            assert(outcome.cost.outputBytes == outcome.region.data.length);
        }
        else
            assert(outcome.region.data.length == 0 && outcome.region.planes.length == 0);
    }
    writefln("format=%s prefixes=%s cases=%s seed=%s accepted=%s rejected=%s",
        format, original.length, cases, seed, accepted, cases - accepted);
}

private void check(string corpus, size_t cases, uint seed, string encodedPath)
{
    const output = dirName(encodedPath);
    foreach (ref test; netpbmCases)
    {
        const name = test.name ~ test.extension;
        const path = buildPath(corpus, name);
        auto encoded = load(path);
        const raw = load(buildPath(corpus, test.name ~ ".raw"));
        const info = inspectImage(encoded);
        assert(info.complete && info.format == F.netpbm);
        assert(info.netpbm == NetpbmImageInfo(test.variant, test.maximum));
        assert(info.rasterStorage == RasterStorageInfo(encoded.length - raw.length,
            rowSize(width, test.depth, test.components), cast(ubyte)(test.components * test.depth), true));
        assert(info.info.representation.alpha.state == MetadataState.absent);
        auto scratch = new ubyte[encoded.length];
        assert(readImage(path, scratch).region.data == raw);
        auto source = new MemorySource(encoded);
        assert(probeImageFormat(source) == FormatProbeResult(F.netpbm, FormatProbeStatus.recognized));
        assert(readImage(source).error == R.unsupportedSourceMode);
        assert(readImage(new SourceReader(source), scratch).region.data == raw);
        checkRead(F.netpbm, encoded, raw, test.depth, test.components);
        ImageEncodeOptions options;
        const fullRange = (1U << test.depth) - 1;
        options.netpbm.maxValue = test.maximum == fullRange ? 0 : test.maximum;
        checkWrite(ImageEncodeRequest(F.netpbm, width, height, test.components, test.depth,
            test.depth == 16 ? ByteOrder.bigEndian : ByteOrder.notApplicable),
            options, raw, buildPath(output, name));
        foreach (direction; [ImageIODirection.read, ImageIODirection.write])
            assert(formatCapabilities(F.netpbm, direction).supports(test.variant));
    }
    write(encodedPath, load(buildPath(output, "bitmap.pbm")));
    assert(readImage(load(buildPath(corpus, "hash-pixel.pgm"))).region.data == [35]);
    assert(readImage(load(buildPath(corpus, "lf-pixel.pgm"))).region.data == [10]);
    ImageEncodeOptions restricted;
    restricted.netpbm.maxValue = 15;
    assert(writeImage(new MemorySink, ImageEncodeRequest(F.netpbm, 1, 1),
        [cast(ubyte)16], 1, restricted).error == W.unsupportedRepresentation);

    foreach (ubyte components; [3, 4])
        foreach (space; [QoiColorSpace.sRgb, QoiColorSpace.linear])
        {
            const label = "color-" ~ components.to!string ~ "-" ~ (cast(ubyte)space).to!string;
            const path = buildPath(corpus, label ~ ".qoi");
            auto encoded = load(path);
            const raw = load(buildPath(corpus, label ~ ".raw"));
            const info = inspectImage(encoded);
            assert(info.complete && info.format == F.qoi && info.qoiColorSpace == space);
            assert(info.info.colorMetadata.transferState == MetadataState.known);
            assert(info.info.colorMetadata.transfer == (space == QoiColorSpace.linear
                ? TransferFunction.linear : TransferFunction.sRGB));
            assert(info.info.representation.alpha == (components == 4
                ? AlphaInfo(MetadataState.known, AlphaSignal.unassociated, 3)
                : AlphaInfo(MetadataState.absent)));
            assert(probeImageFormat(new MemorySource(encoded))
                == FormatProbeResult(F.qoi, FormatProbeStatus.recognized));
            auto scratch = new ubyte[encoded.length];
            assert(readImage(path, scratch).region.data == raw);
            checkRead(F.qoi, encoded, raw, 8, components);
            ImageEncodeOptions options;
            options.qoi.colorSpace = space;
            const request = ImageEncodeRequest(F.qoi, width, height, components, 8);
            checkWrite(request, options, raw, buildPath(output, label ~ ".qoi"));
            foreach (direction; [ImageIODirection.read, ImageIODirection.write])
                assert(formatCapabilities(F.qoi, direction)
                    .supports(components == 3 ? V.qoiRgb : V.qoiRgba));
        }

    assert(formatCapabilities(F.netpbm, ImageIODirection.read).regionAccess == FormatRegionAccess.rasterRows);
    assert(formatCapabilities(F.qoi, ImageIODirection.read).regionAccess == FormatRegionAccess.qoiScan);
    checkInvalid(corpus);
    checkGenerated(F.netpbm, buildPath(corpus, "bitmap.pbm"), cases, seed);
    checkGenerated(F.netpbm, buildPath(corpus, "rgb16.ppm"), cases, seed);
    checkGenerated(F.qoi, buildPath(corpus, "color-4-1.qoi"), cases, seed);
}

private void measure(string corpus, string workload)
{
    enum largeWidth = 1025, largeHeight = 769, components = 3, repetitions = 24;
    const format = workload[0 .. 3] == "pnm" ? F.netpbm : F.qoi;
    const window = ImageWindow(19, 61, 129, 70);
    const samples = load(buildPath(corpus, "large.raw"));
    StopWatch watch;
    ulong checksum;
    size_t encodedBytes;

    if (workload[4 .. $] == "write")
    {
        const request = ImageEncodeRequest(format, largeWidth, largeHeight, components);
        auto warm = new MemorySink;
        assert(writeImage(warm, request, samples, largeWidth * components).complete);
        assert(readImage(warm.data).region.data == samples);
        watch.start();
        foreach (iteration; 0 .. repetitions)
        {
            auto sink = new MemorySink;
            const result = writeImage(sink, request, samples, largeWidth * components);
            assert(result.complete && result.bytesWritten == sink.data.length);
            encodedBytes = result.bytesWritten;
            checksum += sink.data[64];
        }
        watch.stop();
        writefln("input_samples_bytes=%s encoded_output_bytes=%s", samples.length, encodedBytes);
    }
    else
    {
        const operation = workload[4 .. $];
        assert(operation == "read" || operation == "window");
        const selected = operation == "window" ? window : ImageWindow(0, 0, largeWidth, largeHeight);
        const source = load(buildPath(corpus, format == F.netpbm ? "large.ppm" : "large.qoi"));
        auto warm = operation == "window" ? readImageRegion(source, selected) : readImage(source);
        checkRegion(warm, samples, largeWidth, 8, components, selected);
        ImageReadCost cost;
        watch.start();
        foreach (iteration; 0 .. repetitions)
        {
            auto result = operation == "window" ? readImageRegion(source, selected) : readImage(source);
            assert(result.complete);
            cost = result.cost;
            checksum += result.region.data[$ - 1];
        }
        watch.stop();
        writefln("encoded_slice_bytes=%s decoded_sample_bytes=%s returned_bytes=%s",
            cost.encodedBytes, cost.decodedBytes, cost.outputBytes);
    }
    writefln("workload=%s iterations=%s elapsed_ns=%s checksum=%s",
        workload, repetitions, watch.peek.total!"nsecs", checksum);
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
