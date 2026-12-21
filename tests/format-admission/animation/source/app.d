import imageio;
import std.conv : to;
import std.datetime.stopwatch : StopWatch;
import std.file : read, write;
import std.path : buildPath, dirName;
import std.stdio : writefln;
import transport : ByteSink, MemorySink, MemorySource, WriteLimits, WriteResult, WriteValue;

private alias E = ImageReadError;
private alias W = ImageWriteError;
private alias D = AnimationDisposal;
private alias B = AnimationBlend;
private enum width = 5, height = 4;
private immutable AnimationFrameControl[] controls = [
    AnimationFrameControl(ImageWindow(0, 0, 5, 4), AnimationDelay(1, 10), D.keep, B.source),
    AnimationFrameControl(ImageWindow(1, 1, 3, 2), AnimationDelay(2, 0), D.background, B.over),
    AnimationFrameControl(ImageWindow(0, 0, 2, 3), AnimationDelay(15, 1000), D.previous, B.source),
    AnimationFrameControl(ImageWindow(4, 3, 1, 1), AnimationDelay(7, 100), D.keep, B.over),
];

private immutable AnimationFrameControl[] gifControls = [
    AnimationFrameControl(ImageWindow(0, 0, 5, 4), AnimationDelay(10, 100), D.keep, B.source),
    AnimationFrameControl(ImageWindow(1, 1, 3, 2), AnimationDelay(3, 100), D.background, B.over),
    AnimationFrameControl(ImageWindow(0, 0, 2, 3), AnimationDelay(15, 100), D.previous, B.source),
];

private final class ShortSink : ByteSink
{
    private size_t calls;

    override WriteResult write(scope const(ubyte)[] bytes, WriteLimits limits) @safe
    {
        ++calls;
        return WriteResult.success(WriteValue(calls == 2 ? 3 : bytes.length));
    }
}

private ubyte[] load(string path)
{
    return cast(ubyte[])read(path);
}

private AnimationPalette makePalette() @safe
{
    AnimationPalette palette;
    palette.length = 4;
    palette.entries[0] = [210, 43, 61, 255];
    palette.entries[1] = [27, 194, 59, 255];
    palette.entries[2] = [219, 80, 234, 0];
    palette.entries[3] = [33, 75, 235, 255];
    return palette;
}

private void checkRegion(const AnimationFrameOutcome result, AnimationFrameControl control,
    scope const(ubyte)[] raw, bool indexed, bool transparent = true)
{
    assert(result.complete && result.inspection.control == control, result.error.to!string);
    const rect = control.rectangle;
    const region = result.region;
    assert(region.originX == rect.x && region.originY == rect.y);
    assert(region.info.width == rect.width && region.info.height == rect.height);
    assert(region.info.componentCount == (indexed ? 1 : 4));
    assert(region.info.sampleFormat == SampleFormat.u8 && region.info.layout == PixelLayout.interleaved);
    assert(region.storage == PixelStorage.owned && region.data == raw && region.planes.length == 0);
    if (transparent)
        assert(region.info.representation.alpha.signal
            == (indexed ? AlphaSignal.paletteTable : AlphaSignal.unassociated));
    else
        assert(region.info.representation.alpha.state == MetadataState.absent);
    assert(region.info.representation.palette == (indexed ? MetadataState.known : MetadataState.absent));
    assert(result.cost.path == ImageReadPath.animationFrame && result.cost.blocksDecoded == 1
        && result.cost.outputBytes == raw.length);
}

private void checkWrite(string path, bool indexed, scope const(ubyte[])[] expected,
    AnimationEncodeRequest request)
{
    const components = indexed ? 1 : 4;
    auto buffer = new ubyte[(width * components + 3) * height];
    size_t requested;
    auto provider = (size_t index) @safe {
        assert(index == requested++);
        const rect = controls[index].rectangle;
        const row = rect.width * components;
        const stride = row + 3;
        foreach (y; 0 .. rect.height)
            buffer[y * stride .. y * stride + row] = expected[index][y * row .. (y + 1) * row];
        return AnimationFrameInput(controls[index], buffer[0 .. stride * (rect.height - 1) + row], stride);
    };

    auto sink = new MemorySink;
    const written = writeAnimation(sink, request, provider);
    assert(written.complete && written.bytesWritten == sink.data.length && requested == controls.length);
    auto info = inspectAnimation(sink.data);
    assert(info.complete && info.frameCount == controls.length && !info.separateDefaultImage);
    foreach (i; 0 .. controls.length)
        checkRegion(readAnimationFrame(sink.data, i), controls[i], expected[i], indexed);

    AnimationWriteOptions options;
    options.sharedOptions.maximumOutputBytes = written.bytesWritten;
    requested = 0;
    assert(writeAnimationFile(path, request, provider, options).complete);
    assert(requested == controls.length && load(path) == sink.data);

    --options.sharedOptions.maximumOutputBytes;
    requested = 0;
    const overBudget = writeAnimationFile(path, request, provider, options);
    assert(overBudget.error == W.outputLimitExceeded && load(path) == sink.data);
    assert(overBudget.bytesWritten <= options.sharedOptions.maximumOutputBytes);
    ++options.sharedOptions.maximumOutputBytes;

    requested = 0;
    const shortWrite = writeAnimation(new ShortSink, request, provider, options);
    assert(shortWrite.error == W.sinkFailure && shortWrite.bytesWritten == 11 && requested == 0);

    options.hasUnmappedMetadata = true;
    auto rejected = new MemorySink;
    assert(writeAnimation(rejected, request, provider, options).error == W.metadataRejected);
    assert(rejected.data.length == 0);
    options.sharedOptions.metadata = MetadataPolicy.allowLoss;
    assert(writeAnimation(rejected, request, provider, options).metadata == MetadataDisposition.discarded);
    options.hasUnmappedMetadata = false;

    options.sharedOptions.maximumScratchBytes = 0;
    requested = 0;
    assert(writeAnimationFile(path, request, provider, options).error == W.outputLimitExceeded);
    assert(load(path) == sink.data);
    options.sharedOptions.maximumScratchBytes = size_t.max;
    options.maximumFrames = controls.length - 1;
    auto limited = new MemorySink;
    assert(writeAnimation(limited, request, provider, options).error == W.outputLimitExceeded);
    assert(!limited.data.length);
    options.maximumFrames = controls.length;

    auto failing = (size_t index) @safe {
        if (index != 0)
            throw new Exception("consumer frame unavailable");
        return AnimationFrameInput(controls[0], expected[0], width * components);
    };
    const sourceFailure = writeAnimationFile(path, request, failing, options);
    assert(sourceFailure.error == W.sourceFailure && sourceFailure.bytesWritten > 8);
    assert(load(path) == sink.data);
    writefln("%s encoded=%s bytes; %s raw frames and sink limits verified",
        path, written.bytesWritten, controls.length);
}

private void checkApng(string corpus, string output)
{
    const directory = dirName(output);
    foreach (indexed; [false, true])
    {
        const name = indexed ? "indexed" : "rgba";
        auto encoded = load(buildPath(corpus, name ~ ".png"));
        const info = inspectAnimation(encoded);
        assert(info.complete && info.width == width && info.height == height
            && info.frameCount == controls.length && !info.separateDefaultImage);
        assert(info.loop == AnimationLoop(AnimationLoopKind.playCount, 3));
        assert(info.pixels == (indexed ? AnimationPixelFormat.indexed8 : AnimationPixelFormat.rgba8));
        assert(formatCapabilities(ImageFormat.png, ImageIODirection.read).supports(FormatVariant.pngAnimation));
        assert(formatCapabilities(ImageFormat.png, ImageIODirection.write).supports(FormatVariant.pngAnimation));

        ubyte[][] expected;
        foreach (i, ref control; controls)
        {
            expected ~= load(buildPath(corpus, name ~ "-" ~ i.to!string ~ ".raw"));
            const inspected = inspectAnimationFrame(encoded, i);
            assert(inspected.complete && inspected.control == control && !inspected.interlaced);
            assert(inspected.palette == (indexed ? makePalette() : AnimationPalette.init));
            checkRegion(readAnimationFrame(encoded, i), control, expected[i], indexed);
        }
        assert(inspectAnimationFrame(encoded, 1).control.delay.ticksPerSecond == 100);
        assert(readAnimationFrame(encoded, controls.length).error == E.invalidFrame);
        assert(readImage(encoded).region.data == expected[0]);

        AnimationReadLimits limits;
        limits.image.maximumPixels = controls[1].rectangle.width * controls[1].rectangle.height;
        limits.image.maximumOutputBytes = expected[1].length;
        auto owned = readAnimationFrame(encoded, 1, limits);
        assert(owned.complete && readAnimationFrame(encoded, 0, limits).error == E.sizeLimit);
        --limits.image.maximumOutputBytes;
        assert(readAnimationFrame(encoded, 1, limits).error == E.sizeLimit);
        ++limits.image.maximumOutputBytes;
        limits.image.maximumScratchBytes = 0;
        assert(readAnimationFrame(encoded, 1, limits).error == E.sizeLimit);
        limits.image.maximumScratchBytes = ImageReadLimits.init.maximumScratchBytes;
        limits.maximumFrames = controls.length - 1;
        assert(inspectAnimation(encoded, limits).error == E.sizeLimit);
        limits.maximumFrames = controls.length;
        limits.image.maximumEncodedBytes = encoded.length - 1;
        assert(readAnimationFrame(encoded, 1, limits).error == E.sizeLimit);
        encoded[] = 0;
        checkRegion(owned, controls[1], expected[1], indexed);

        auto request = AnimationEncodeRequest(ImageFormat.png, width, height,
            cast(uint)controls.length, 3, info.pixels, indexed ? makePalette() : AnimationPalette.init);
        checkWrite(indexed ? buildPath(directory, "indexed-output.png") : output, indexed, expected, request);
    }

    auto poster = load(buildPath(corpus, "poster.png"));
    const posterInfo = inspectAnimation(poster);
    assert(posterInfo.complete && posterInfo.separateDefaultImage && posterInfo.frameCount == 3);
    assert(posterInfo.loop == AnimationLoop(AnimationLoopKind.playCount, 0));
    assert(readImage(poster).region.data == load(buildPath(corpus, "poster.raw")));
    checkRegion(readAnimationFrame(poster, 0), controls[1],
        load(buildPath(corpus, "rgba-1.raw")), false);
}

private AnimationPalette gifPalette(bool local = false) @safe
{
    auto palette = makePalette();
    palette.entries[2][3] = 255;
    if (local)
    {
        const first = palette.entries[0];
        palette.entries[0 .. 3] = [palette.entries[1], palette.entries[2], palette.entries[3]];
        palette.entries[3] = first;
        palette.entries[2][3] = 0;
    }
    return palette;
}

private void checkGif(string corpus, string output)
{
    const format = ImageFormat.gif;
    auto input = load(buildPath(corpus, "headers.gif"));
    assert(probeImageFormat(new MemorySource(input))
        == FormatProbeResult(format, FormatProbeStatus.recognized));
    foreach (direction; [ImageIODirection.read, ImageIODirection.write])
        assert(formatCapabilities(format, direction).supports(FormatVariant.gifAnimation));
    const sequence = inspectAnimation(input);
    assert(sequence.complete && sequence.format == format);
    assert(sequence.width == width && sequence.height == height && sequence.frameCount == gifControls.length);
    assert(sequence.pixels == AnimationPixelFormat.indexed8 && sequence.backgroundIndex == 0);
    assert(sequence.backgroundRgb == [210, 43, 61]);
    assert(sequence.loop == AnimationLoop(AnimationLoopKind.repeatCount, 2));
    assert(inspectAnimationFrame(input, gifControls.length).sequence.error == E.invalidFrame);
    assert(readAnimationFrame(input, gifControls.length).error == E.invalidFrame);

    ubyte[][] expected;
    foreach (i, ref control; gifControls)
    {
        expected ~= load(buildPath(corpus, "gif-" ~ i.to!string ~ ".raw"));
        const frame = readAnimationFrame(input, i);
        const local = i == 1;
        checkRegion(frame, control, expected[i], true, local);
        assert(frame.inspection.interlaced == local);
        assert(frame.inspection.palette == gifPalette(local));
    }

    auto interlaced = load(buildPath(corpus, "interlace.gif"));
    const interlaceRead = readAnimationFrame(interlaced, 0);
    assert(interlaceRead.complete && interlaceRead.inspection.interlaced);
    assert(interlaceRead.region.data == load(buildPath(corpus, "interlace.raw")));

    AnimationReadLimits limits;
    limits.image.maximumPixels = 6;
    limits.image.maximumOutputBytes = 6;
    auto owned = readAnimationFrame(input, 1, limits);
    assert(owned.complete && readAnimationFrame(input, 0, limits).error == E.sizeLimit);
    limits.image.maximumScratchBytes = 0;
    assert(readAnimationFrame(input, 1, limits).error == E.sizeLimit);
    limits.image.maximumScratchBytes = ImageReadLimits.init.maximumScratchBytes;
    limits.image.maximumEncodedBytes = input.length - 1;
    assert(inspectAnimation(input, limits).error == E.sizeLimit);
    assert(inspectAnimation(input, AnimationReadLimits(maximumFrames: 2)).error == E.sizeLimit);
    input[] = 0;
    checkRegion(owned, gifControls[1], expected[1], true);
    assert(owned.inspection.palette.entries[2] == [33, 75, 235, 0]);

    auto request = AnimationEncodeRequest(format, width, height, cast(uint)gifControls.length,
        3, AnimationPixelFormat.indexed8, gifPalette());
    auto buffer = new ubyte[(width + 3) * height];
    size_t requested;
    auto provider = (size_t index) @safe {
        assert(index == requested++);
        const rect = gifControls[index].rectangle;
        const stride = rect.width + 3;
        foreach (y; 0 .. rect.height)
            buffer[y * stride .. y * stride + rect.width] =
                expected[index][y * rect.width .. (y + 1) * rect.width];
        return AnimationFrameInput(gifControls[index], buffer[0 .. stride * (rect.height - 1) + rect.width],
            stride, index == 1 ? gifPalette(true) : AnimationPalette.init);
    };

    auto sink = new MemorySink;
    const written = writeAnimation(sink, request, provider);
    assert(written.complete && written.bytesWritten == sink.data.length && requested == gifControls.length);
    foreach (i, ref control; gifControls)
    {
        const frame = readAnimationFrame(sink.data, i);
        checkRegion(frame, control, expected[i], true, i == 1);
        assert(!frame.inspection.interlaced && frame.inspection.palette == gifPalette(i == 1));
    }

    const path = buildPath(dirName(output), "gif-output.gif");
    AnimationWriteOptions options;
    options.sharedOptions.maximumOutputBytes = written.bytesWritten;
    requested = 0;
    assert(writeAnimationFile(path, request, provider, options).complete);
    assert(requested == gifControls.length && load(path) == sink.data);
    --options.sharedOptions.maximumOutputBytes;
    requested = 0;
    assert(writeAnimationFile(path, request, provider, options).error == W.outputLimitExceeded);
    assert(load(path) == sink.data);
    ++options.sharedOptions.maximumOutputBytes;

    requested = 0;
    const shortWrite = writeAnimation(new ShortSink, request, provider, options);
    assert(shortWrite.error == W.sinkFailure && shortWrite.bytesWritten == 16 && requested == 0);
    options.hasUnmappedMetadata = true;
    auto untouched = new MemorySink;
    assert(writeAnimation(untouched, request, provider, options).error == W.metadataRejected);
    assert(!untouched.data.length);
    options.sharedOptions.metadata = MetadataPolicy.allowLoss;
    assert(writeAnimation(untouched, request, provider, options).metadata == MetadataDisposition.discarded);
    options.hasUnmappedMetadata = false;

    options.sharedOptions.maximumScratchBytes = 0;
    requested = 0;
    assert(writeAnimationFile(path, request, provider, options).error == W.outputLimitExceeded);
    assert(load(path) == sink.data);
    options.sharedOptions.maximumScratchBytes = size_t.max;
    options.maximumFrames = gifControls.length - 1;
    auto limited = new MemorySink;
    assert(writeAnimation(limited, request, provider, options).error == W.outputLimitExceeded);
    assert(!limited.data.length);

    foreach (plays; [0U, 1U])
    {
        request.playCount = plays;
        requested = 0;
        auto loopSink = new MemorySink;
        assert(writeAnimation(loopSink, request, provider).complete);
        assert(inspectAnimation(loopSink.data).loop == AnimationLoop(
            plays == 0 ? AnimationLoopKind.repeatCount : AnimationLoopKind.unspecified, 0));
    }
    writefln("GIF encoded=%s bytes; %s raw frames, palettes, interlace and limits verified",
        written.bytesWritten, gifControls.length);
}

private void checkInvalid(string corpus)
{
    const string[][E] invalid = [
        E.truncatedInput: ["short-frame.png", "short.gif"],
        E.sizeLimit: ["count-huge.png"],
        E.checksumFailure: ["bad-crc.png"],
        E.malformedInput: ["count-high.png", "count-low.png", "count-zero.png",
            "bad-sequence.png", "bad-rectangle.png", "bad-default.png", "bad-disposal.png", "bad-index.png", "extra.gif"],
        E.codecFailure: ["bad-deflate.png"],
    ];
    foreach (kind, names; invalid)
        foreach (name; names)
        {
            const result = readAnimationFrame(load(buildPath(corpus, name)), 1);
            assert(result.error == kind, name ~ ": " ~ result.error.to!string);
            assert(!result.region.data.length && !result.region.planes.length);
            writefln("%s -> %s", name, kind);
        }
    foreach (name; ["short-pixels.gif", "bad-index.gif", "missing-eoi.gif"])
    {
        const result = readAnimationFrame(load(buildPath(corpus, name)), 0);
        const expected = name == "missing-eoi.gif" ? E.truncatedInput : E.malformedInput;
        assert(result.error == expected && !result.region.data.length, name ~ ": " ~ result.error.to!string);
        writefln("%s -> %s", name, result.error);
    }
    // A selected-frame error in a later zlib stream must not require decoding it
    // when the consumer reads the first frame.
    assert(readAnimationFrame(load(buildPath(corpus, "bad-deflate.png")), 0).complete);
}

private void checkGenerated(string corpus, size_t cases, uint seed)
{
    foreach (name; ["rgba.png", "headers.gif"])
    {
        const original = load(buildPath(corpus, name));
        const limits = AnimationReadLimits(ImageReadLimits(4096, 4096, 4096, 4096), 16);
        foreach (length; 0 .. original.length)
            assert(!inspectAnimation(original[0 .. length], limits).complete);
        uint state = seed;
        size_t accepted;
        auto input = original.dup;
        foreach (iteration; 0 .. cases)
        {
            input[] = original[];
            state = state * 1664525U + 1013904223U;
            input[(state >> 8) % input.length] ^= cast(ubyte)(1U << (state >> 29));
            const sequence = inspectAnimation(input, limits);
            const result = readAnimationFrame(input, 1, limits);
            if (sequence.complete)
            {
                ++accepted;
                assert(sequence.frameCount != 0 && sequence.frameCount <= limits.maximumFrames);
            }
            if (result.complete)
                assert(result.region.data.length <= limits.image.maximumOutputBytes);
            else
                assert(!result.region.data.length);
        }
        writefln("file=%s prefixes=%s cases=%s seed=%s accepted=%s rejected=%s",
            name, original.length, cases, seed, accepted, cases - accepted);
    }
}

private void measureGif(string corpus, string workload)
{
    enum width = 513, height = 257, repetitions = 24;
    const expected = load(buildPath(corpus, "large-gif.raw"));
    auto partial = new ubyte[129 * 71];
    const request = AnimationEncodeRequest(ImageFormat.gif, width, height, 2, 0,
        AnimationPixelFormat.indexed8, gifPalette());
    const full = AnimationFrameControl(ImageWindow(0, 0, width, height));
    const patch = AnimationFrameControl(ImageWindow(23, 41, 129, 71));
    auto provider = (size_t index) @safe => index == 0
        ? AnimationFrameInput(full, expected, width)
        : AnimationFrameInput(patch, partial, 129);
    StopWatch watch;
    ulong checksum;
    size_t count;
    if (workload == "gif-write")
    {
        auto warm = new MemorySink;
        assert(writeAnimation(warm, request, provider).complete);
        assert(readAnimationFrame(warm.data, 0).region.data == expected);
        watch.start();
        foreach (i; 0 .. repetitions)
        {
            auto sink = new MemorySink;
            const result = writeAnimation(sink, request, provider);
            assert(result.complete);
            count = result.bytesWritten;
            checksum += sink.data[$ - 1];
        }
        watch.stop();
        writefln("encoded_output_bytes=%s input_sample_bytes=%s", count, expected.length + partial.length);
    }
    else
    {
        const encoded = load(buildPath(corpus, "large.gif"));
        assert(readAnimationFrame(encoded, 0).region.data == expected);
        watch.start();
        foreach (i; 0 .. repetitions)
        {
            auto result = readAnimationFrame(encoded, 0);
            assert(result.complete);
            count = result.cost.outputBytes;
            checksum += result.region.data[$ - 1];
        }
        watch.stop();
        writefln("encoded_slice_bytes=%s output_bytes=%s decoded_frames=1", encoded.length, count);
    }
    writefln("workload=%s iterations=%s elapsed_ns=%s checksum=%s",
        workload, repetitions, watch.peek.total!"nsecs", checksum);
}

private void measure(string corpus, string workload)
{
    if (workload == "gif-read" || workload == "gif-write")
    {
        measureGif(corpus, workload);
        return;
    }
    enum largeWidth = 513, largeHeight = 257, repetitions = 24;
    immutable first = AnimationFrameControl(ImageWindow(0, 0, largeWidth, largeHeight),
        AnimationDelay(1, 10), D.keep, B.source);
    immutable partial = AnimationFrameControl(ImageWindow(23, 41, 129, 71),
        AnimationDelay(1, 30), D.previous, B.over);
    const frames = [load(buildPath(corpus, "large-0.raw")), load(buildPath(corpus, "large-1.raw"))];
    const request = AnimationEncodeRequest(ImageFormat.png, largeWidth, largeHeight, 2);

    StopWatch watch;
    ulong checksum;
    size_t encodedBytes, outputBytes;
    if (workload == "write-apng")
    {
        auto provider = (size_t index) @safe {
            const control = index == 0 ? first : partial;
            return AnimationFrameInput(control, frames[index], control.rectangle.width * 4);
        };
        auto warm = new MemorySink;
        assert(writeAnimation(warm, request, provider).complete);
        assert(readAnimationFrame(warm.data, 1).region.data == frames[1]);
        watch.start();
        foreach (i; 0 .. repetitions)
        {
            auto sink = new MemorySink;
            const result = writeAnimation(sink, request, provider);
            assert(result.complete);
            encodedBytes = result.bytesWritten;
            checksum += sink.data[$ - 1];
        }
        watch.stop();
        writefln("encoded_output_bytes=%s input_sample_bytes=%s", encodedBytes,
            frames[0].length + frames[1].length);
    }
    else
    {
        assert(workload == "first-frame" || workload == "partial-frame");
        const index = workload == "first-frame" ? 0 : 1;
        const encoded = load(buildPath(corpus, "large.png"));
        auto warm = readAnimationFrame(encoded, index);
        checkRegion(warm, index == 0 ? first : partial, frames[index], false);
        watch.start();
        foreach (i; 0 .. repetitions)
        {
            auto result = readAnimationFrame(encoded, index);
            assert(result.complete);
            outputBytes = result.cost.outputBytes;
            checksum += result.region.data[$ - 1];
        }
        watch.stop();
        writefln("encoded_slice_bytes=%s output_bytes=%s decoded_frames=1", encoded.length, outputBytes);
    }
    writefln("workload=%s iterations=%s elapsed_ns=%s checksum=%s",
        workload, repetitions, watch.peek.total!"nsecs", checksum);
}

int main(string[] args)
{
    if (args.length == 6 && args[1] == "check")
    {
        checkApng(args[2], args[5]);
        checkGif(args[2], args[5]);
        checkInvalid(args[2]);
        checkGenerated(args[2], to!size_t(args[3]), to!uint(args[4]));
    }
    else if (args.length == 4 && args[1] == "measure")
        measure(args[2], args[3]);
    else
        return 2;
    return 0;
}
