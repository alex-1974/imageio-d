import imageio;
import std.conv : to;
import std.datetime.stopwatch : StopWatch;
import std.file : read, write;
import std.path : buildPath, dirName;
import std.stdio : writefln;
import transport : ByteSink, MemorySink, MemorySource, SourceReader, WriteError, WriteFailure,
    WriteLimits, WriteResult, WriteValue;

private enum width = 5, height = 3;
private alias F = ImageFormat;
private alias R = ImageReadError;
private alias W = ImageWriteError;

private final class ShortSink : ByteSink
{
    bool reportFailure;

    this(bool reportFailure) @safe
    {
        this.reportFailure = reportFailure;
    }

    override WriteResult write(scope const(ubyte)[] bytes, WriteLimits limits) @safe
    {
        assert(bytes.length > 4);
        return reportFailure
            ? WriteResult.failure(WriteFailure(WriteError.destinationFailure, 4))
            : WriteResult.success(WriteValue(4));
    }
}

private ubyte[] load(string path)
{
    return cast(ubyte[])read(path);
}

private void checkRegion(ImageReadOutcome decoded, scope const(ubyte)[] raw,
    size_t fullWidth, size_t components, ImageWindow window)
{
    assert(decoded.complete);
    assert(decoded.region.storage == PixelStorage.owned && decoded.region.planes.length == 0);
    assert(decoded.region.originX == window.x && decoded.region.originY == window.y);
    assert(decoded.region.info.width == window.width && decoded.region.info.height == window.height);
    assert(decoded.region.info.componentCount == components);
    assert(decoded.region.info.sampleFormat == SampleFormat.u8);
    assert(decoded.region.info.layout == PixelLayout.interleaved);
    assert(decoded.region.info.sourceModel == (components == 1 ? SourceModel.gray : SourceModel.rgb));
    assert(decoded.region.info.representation.samples == SampleRepresentation(
        SampleNumericType.unsignedInteger, 8, SamplePacking.byteAligned, ByteOrder.notApplicable,
        MetadataState.known));
    const stride = window.width * components;
    assert(decoded.region.info.sampleStrideBytes == components);
    assert(decoded.region.info.rowStrideBytes == stride);
    assert(decoded.region.data.length == stride * window.height);
    assert(decoded.cost.path == ImageReadPath.rasterRows && decoded.cost.blocksDecoded == 0);
    assert(decoded.cost.outputBytes == decoded.region.data.length);
    assert(decoded.cost.decodedBytes == decoded.cost.outputBytes);
    foreach (y; 0 .. window.height)
    {
        const inputOffset = ((window.y + y) * fullWidth + window.x) * components;
        assert(decoded.region.data[y * stride .. (y + 1) * stride]
            == raw[inputOffset .. inputOffset + stride]);
    }
}

private void checkRead(F format, ubyte[] encoded, scope const(ubyte)[] raw,
    ubyte components, RasterStorageInfo storage, AlphaInfo alpha)
{
    const inspection = inspectImage(format, encoded);
    assert(inspection.complete && inspection.format == format);
    assert(inspection.info.width == width && inspection.info.height == height);
    assert(inspection.rasterStorage == storage);
    assert(inspection.info.representation.alpha == alpha);

    auto ranged = new MemorySource(encoded);
    const probe = probeImageFormat(ranged);
    if (format == F.bmp)
    {
        assert(probe == FormatProbeResult(F.bmp, FormatProbeStatus.recognized));
        assert(inspectImage(encoded).rasterStorage == storage);
        assert(readImage(encoded).region.data == raw);
        assert(readImage(ranged).error == R.unsupportedSourceMode);
    }
    else
    {
        assert(probe.status == FormatProbeStatus.unknown);
        assert(readImage(encoded).error == R.unsupportedFormat);
    }

    const window = ImageWindow(2, 1, 3, 2);
    auto limits = ImageReadLimits(encoded.length, 0, 6 * components, 6);
    auto cropped = readImageRegion(format, encoded, window, limits);
    checkRegion(cropped, raw, width, components, window);
    assert(cropped.cost.encodedBytes == encoded.length);
    assert(readImage(format, encoded, limits).error == R.sizeLimit);
    --limits.maximumEncodedBytes;
    assert(inspectImage(format, encoded, limits).error == R.sizeLimit);
    ++limits.maximumEncodedBytes;
    --limits.maximumOutputBytes;
    assert(readImageRegion(format, encoded, window, limits).error == R.sizeLimit);
    ++limits.maximumOutputBytes;
    --limits.maximumPixels;
    assert(readImageRegion(format, encoded, window, limits).error == R.sizeLimit);
    assert(readImageRegion(format, encoded, ImageWindow(size_t.max, 0, 1, 1)).error
        == R.invalidRegion);
    assert(readImageRegion(format, encoded, ImageWindow(0, 0, 0, 2)).error == R.invalidRegion);
    auto decoded = readImage(format, encoded);
    checkRegion(decoded, raw, width, components, ImageWindow(0, 0, width, height));
    encoded[] = 0;
    assert(decoded.region.data == raw);
    checkRegion(cropped, raw, width, components, window);
}

private void checkWrite(ImageEncodeRequest request, ImageEncodeOptions options,
    scope const(ubyte)[] raw, string path)
{
    const rowBytes = width * request.components;
    const stride = rowBytes + 5;
    // The last input row has no padding; intermediate rows have unused bytes.
    auto padded = new ubyte[stride * (height - 1) + rowBytes];
    padded[] = 0xf1;
    foreach (y; 0 .. height)
        padded[y * stride .. y * stride + rowBytes] = raw[y * rowBytes .. (y + 1) * rowBytes];

    auto sink = new MemorySink;
    const written = writeImage(sink, request, padded, stride, options);
    assert(written.complete && written.bytesWritten == sink.data.length);
    assert(readImage(request.format, sink.data).region.data == raw);
    options.sharedOptions.maximumOutputBytes = written.bytesWritten;
    options.sharedOptions.maximumScratchBytes = 0;
    assert(writeImageFile(path, request, padded, stride, options).complete);
    assert(load(path) == sink.data);
    foreach (reportFailure; [false, true])
    {
        const shortWrite = writeImage(new ShortSink(reportFailure), request, padded, stride, options);
        assert(shortWrite.error == W.sinkFailure && shortWrite.bytesWritten == 4);
    }

    auto empty = new MemorySink;
    --options.sharedOptions.maximumOutputBytes;
    const overBudget = writeImage(empty, request, padded, stride, options);
    assert(overBudget.error == W.outputLimitExceeded && overBudget.bytesWritten == 0 && !empty.data.length);
    assert(writeImageFile(path, request, padded, stride, options).error == W.outputLimitExceeded);
    assert(load(path) == sink.data);
    ++options.sharedOptions.maximumOutputBytes;
    assert(writeImage(empty, request, padded[0 .. $ - 1], stride, options).error == W.truncatedInput);
    assert(writeImage(empty, request, padded, rowBytes - 1, options).error == W.invalidDimensions);
    auto unsupported = request;
    unsupported.bitDepth = 16;
    assert(writeImage(empty, unsupported, padded, stride, options).error == W.unsupportedRepresentation);
    unsupported = request;
    unsupported.height = uint.max;
    assert(writeImage(empty, unsupported, padded, stride, options).error == W.invalidDimensions);
    options.hasUnmappedMetadata = true;
    assert(writeImage(empty, request, padded, stride, options).error == W.metadataRejected);
    assert(empty.data.length == 0);
    options.sharedOptions.metadata = MetadataPolicy.allowLoss;
    assert(writeImage(empty, request, padded, stride, options).metadata == MetadataDisposition.discarded);
    writefln("%s %s bytes, exact round-trip, limit/sink/metadata checks passed", path, written.bytesWritten);
}

private void checkInvalid(string corpus)
{
    const string[][R] invalid = [
        R.truncatedInput: ["bmp-truncated.bmp", "bmp-past-end.bmp", "bmp-huge.bmp",
            "dib-short.dib", "tga-truncated.tga", "tga-short-id.tga", "tga-huge.tga"],
        R.malformedInput: ["bmp-overlapping-offset.bmp", "bmp-invalid-size.bmp", "bmp-invalid-image-size.bmp",
            "bmp-invalid-planes.bmp", "bmp-invalid-height.bmp", "bmp-zero-width.bmp", "tga-invalid-width.tga",
            "tga-overlapping-extension.tga", "tga-past-end-extension.tga", "tga-small-extension.tga",
            "tga-past-end-developer.tga"],
        R.unsupportedRepresentation: ["bmp-bitfields.bmp", "bmp-rle.bmp", "bmp-new-header.bmp",
            "dib-palette.dib", "dib-core.dib", "tga-rle.tga", "tga-indexed.tga",
            "tga-interleaved.tga", "tga-bad-attributes.tga", "tga-unknown-alpha-type.tga"],
    ];
    foreach (kind, names; invalid)
        foreach (name; names)
        {
            const format = name[$ - 3 .. $] == "bmp" ? F.bmp : name[$ - 3 .. $] == "dib" ? F.dib : F.tga;
            const data = load(buildPath(corpus, name));
            const outcome = readImage(format, data);
            assert(outcome.error == kind, name ~ " returned " ~ outcome.error.to!string);
            assert(outcome.region.data.length == 0 && outcome.region.planes.length == 0);
            assert(inspectImage(format, data).error == kind);
            writefln("%s -> %s", name, kind);
        }
}

private void checkGenerated(F format, string path, size_t cases, uint initialSeed)
{
    const original = load(path);
    const limits = ImageReadLimits(4096, 0, 4096, 4096);
    foreach (length; 0 .. original.length)
    {
        const outcome = readImage(format, original[0 .. length], limits);
        assert(!outcome.complete && outcome.region.data.length == 0);
    }
    auto input = original.dup;
    uint state = initialSeed;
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
    writefln("format=%s prefixes=%s generated_cases=%s seed=%s accepted=%s rejected=%s",
        format, original.length, cases, initialSeed, accepted, cases - accepted);
}

private void check(string corpus, size_t cases, uint seed, string encodedPath)
{
    auto gray = load(buildPath(corpus, "gray.raw"));
    auto rgb = load(buildPath(corpus, "rgb.raw"));
    auto rgba = load(buildPath(corpus, "rgba.raw"));
    const output = dirName(encodedPath);
    const absent = AlphaInfo(MetadataState.absent);
    const straight = AlphaInfo(MetadataState.known, AlphaSignal.unassociated, 3);
    const associated = AlphaInfo(MetadataState.known, AlphaSignal.associated, 3);
    const unknown = AlphaInfo(MetadataState.unknown);

    foreach (format; [F.bmp, F.dib])
        foreach (ubyte bits; [24, 32])
            foreach (top; [false, true])
            {
                const name = "bmp-" ~ bits.to!string ~ (top ? "-top." : "-bottom.") ~ format.to!string;
                const storage = RasterStorageInfo(format == F.bmp ? 57 : 40,
                    bits == 24 ? 16 : 20, bits, top);
                checkRead(format, load(buildPath(corpus, name)), rgb, 3, storage, absent);
                ImageEncodeOptions options;
                options.bmp = BmpEncodeOptions(top, bits == 32);
                checkWrite(ImageEncodeRequest(format, width, height, 3), options, rgb,
                    buildPath(output, name));
            }
    write(encodedPath, load(buildPath(output, "bmp-24-bottom.bmp")));
    const bmpPath = buildPath(corpus, "bmp-24-top.bmp");
    auto bmp = load(bmpPath);
    auto scratch = new ubyte[bmp.length];
    assert(readImage(bmpPath, scratch).region.data == rgb);
    auto reader = new SourceReader(new MemorySource(bmp));
    assert(readImage(reader, scratch).region.data == rgb);
    assert(readImage(F.bmp, bmp).region.data == rgb);
    assert(readImage(F.png, bmp).error == R.malformedInput);
    assert(readImage(F.bmp, load(buildPath(corpus, "bmp-zero-sizes.bmp"))).region.data == rgb);

    foreach (index, label; ["gray", "rgb", "bgrx", "rgba"])
        foreach (top; [false, true])
            foreach (right; [false, true])
            {
                const components = cast(ubyte)[1, 3, 3, 4][index];
                const bits = cast(ubyte)[8, 24, 32, 32][index];
                auto raw = components == 1 ? gray : components == 3 ? rgb : rgba;
                const name = "tga-" ~ label ~ (top ? "-top" : "-bottom")
                    ~ (right ? "-right.tga" : "-left.tga");
                checkRead(F.tga, load(buildPath(corpus, name)), raw, components,
                    RasterStorageInfo(25, width * (bits / 8), bits, top, right),
                    components == 4 ? straight : absent);
                ImageEncodeOptions options;
                options.tga = TgaEncodeOptions(!top, right, label == "bgrx");
                checkWrite(ImageEncodeRequest(F.tga, width, height, components), options, raw,
                    buildPath(output, name));
            }

    foreach (index, name; ["associated", "undefined", "ignored", "legacy-alpha"])
    {
        const alpha = [associated, unknown, absent, unknown][index];
        auto raw = index == 2 ? rgb : rgba;
        checkRead(F.tga, load(buildPath(corpus, "tga-" ~ name ~ ".tga")), raw,
            index == 2 ? 3 : 4, RasterStorageInfo(index == 3 ? 18 : 25, width * 4, 32, true), alpha);
    }

    foreach (direction; [ImageIODirection.read, ImageIODirection.write])
    {
        assert(formatCapabilities(F.bmp, direction).supports(FormatVariant.bmpInfoRgb24));
        assert(formatCapabilities(F.dib, direction).supports(FormatVariant.bmpInfoRgb32));
        const tga = formatCapabilities(F.tga, direction);
        assert(tga.supports(FormatVariant.tgaGray8) && tga.supports(FormatVariant.tgaTrueColor24)
            && tga.supports(FormatVariant.tgaTrueColor32) && tga.bitDepths == [8]);
    }
    assert(formatCapabilities(F.tga, ImageIODirection.read).regionAccess == FormatRegionAccess.rasterRows);
    checkInvalid(corpus);
    checkGenerated(F.bmp, bmpPath, cases, seed);
    checkGenerated(F.dib, buildPath(corpus, "bmp-24-top.dib"), cases, seed);
    checkGenerated(F.tga, buildPath(corpus, "tga-rgb-top-left.tga"), cases, seed);
}

private void measure(string corpus, string workload)
{
    enum largeWidth = 1025, largeHeight = 769, components = 3, repetitions = 24;
    const format = workload[0 .. 3] == "bmp" ? F.bmp : F.tga;
    const window = ImageWindow(19, 61, 129, 70);
    const samples = load(buildPath(corpus, "large.raw"));
    const request = ImageEncodeRequest(format, largeWidth, largeHeight, components);
    size_t encodedBytes, outputBytes, decodedBytes;
    ulong checksum;
    StopWatch watch;

    if (workload[4 .. $] == "write")
    {
        auto warm = new MemorySink;
        assert(writeImage(warm, request, samples, largeWidth * components).complete);
        assert(readImage(format, warm.data).region.data == samples);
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
        const source = load(buildPath(corpus, "large." ~ format.to!string));
        auto warm = operation == "window"
            ? readImageRegion(format, source, selected) : readImage(format, source);
        checkRegion(warm, samples, largeWidth, components, selected);
        watch.start();
        foreach (iteration; 0 .. repetitions)
        {
            auto result = operation == "window"
                ? readImageRegion(format, source, selected) : readImage(format, source);
            assert(result.complete);
            encodedBytes = cast(size_t)result.cost.encodedBytes;
            outputBytes = result.cost.outputBytes;
            decodedBytes = cast(size_t)result.cost.decodedBytes;
            checksum += result.region.data[$ - 1];
        }
        watch.stop();
        writefln("encoded_slice_bytes=%s decoded_sample_bytes=%s returned_bytes=%s",
            encodedBytes, decodedBytes, outputBytes);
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
