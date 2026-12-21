import imageio;
import std.conv : to;
import std.datetime.stopwatch : StopWatch;
import std.file : read, write;
import std.path : buildPath, dirName;
import std.stdio : writefln;
import transport : ByteSink, MemorySink, MemorySource, WriteLimits, WriteResult, WriteValue;

private alias E = ImageReadError;
private alias W = ImageWriteError;
private alias F = ImageFormat;

private struct DibCase
{
    string name;
    uint width, height;
    ushort bits;
    IconPayload payload;
    bool alpha;
}

private immutable DibCase[] dibCases = [
    DibCase("odd4", 17, 13, 4, IconPayload.dib4),
    DibCase("rgb8", 32, 32, 8, IconPayload.dib8),
    DibCase("rgba32", 48, 48, 32, IconPayload.dib32, true),
    DibCase("rgbx32", 24, 24, 32, IconPayload.dib32),
];

private final class ShortSink : ByteSink
{
    size_t calls;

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

private void checkDib(const IconRepresentationOutcome decoded, in DibCase fixture, string corpus)
{
    assert(decoded.complete, decoded.error.to!string);
    const entry = decoded.entry;
    assert(entry.payload == fixture.payload && entry.width == fixture.width
        && entry.height == fixture.height && entry.bitsPerPixel == fixture.bits && entry.scale == 1);
    const region = decoded.region;
    assert(region.storage == PixelStorage.owned && region.planes.length == 0);
    assert(region.info.width == fixture.width && region.info.height == fixture.height);
    assert(region.info.sampleFormat == SampleFormat.u8 && region.info.layout == PixelLayout.interleaved);
    const indexed = fixture.bits < 32;
    assert(region.info.componentCount == (indexed ? 1 : fixture.alpha ? 4 : 3));
    assert(region.info.representation.palette == (indexed ? MetadataState.known : MetadataState.absent));
    assert(region.info.representation.samples.bitDepth == (indexed ? fixture.bits : 8));
    assert(region.info.representation.samples.packing == (fixture.bits == 4
        ? SamplePacking.mostSignificantBitsFirst : SamplePacking.byteAligned));
    assert(region.info.representation.alpha == (fixture.alpha
        ? AlphaInfo(MetadataState.known, AlphaSignal.unassociated, 3) : AlphaInfo(MetadataState.absent)));
    assert(region.data == load(buildPath(corpus, fixture.name ~ ".raw")));
    assert(decoded.paletteRgb == load(buildPath(corpus, fixture.name ~ ".rgb")));
    assert(decoded.andMask == load(buildPath(corpus, fixture.name ~ ".mask")));
    assert(decoded.maskRowStrideBytes == (fixture.width + 7) / 8);
    assert(decoded.cost.path == ImageReadPath.rasterRows && decoded.cost.encodedBytes == entry.length);
    assert(decoded.cost.outputBytes == region.data.length + decoded.andMask.length + decoded.paletteRgb.length);
}

private void checkPng(const IconRepresentationOutcome decoded, scope const(ubyte)[] expected,
    uint size, ubyte scale, uint typeCode = 0)
{
    assert(decoded.complete, decoded.error.to!string);
    assert(decoded.entry.width == size && decoded.entry.height == size && decoded.entry.scale == scale);
    assert(decoded.entry.payload == IconPayload.png && decoded.entry.typeCode == typeCode);
    assert(decoded.entry.bitsPerPixel == 32);
    assert(decoded.region.storage == PixelStorage.owned && decoded.region.info.componentCount == 4);
    assert(decoded.region.info.representation.alpha == AlphaInfo(MetadataState.known, AlphaSignal.unassociated, 3));
    assert(decoded.region.data == expected && !decoded.andMask.length && !decoded.paletteRgb.length);
}

private IconWriteEntry[] icoSources(string corpus)
{
    IconWriteEntry[] entries;
    foreach (ref test; dibCases)
    {
        const input = load(buildPath(corpus, test.name ~ ".raw"));
        const bits = test.bits == 32 && !test.alpha ? 24 : test.bits;
        const row = (test.width * bits + 7) / 8;
        const stride = row + 5;
        auto padded = new ubyte[stride * (test.height - 1) + row];
        padded[] = 0xed;
        foreach (y; 0 .. test.height)
        {
            padded[y * stride .. y * stride + row] = input[y * row .. (y + 1) * row];
            if (test.bits == 4)
                padded[y * stride + row - 1] |= 15; // Ignored nibble.
        }
        auto mask = load(buildPath(corpus, test.name ~ ".mask"));
        if (test.width % 8 != 0)
        {
            const maskStride = (test.width + 7) / 8;
            foreach (y; 0 .. test.height)
                mask[(y + 1) * maskStride - 1] |= cast(ubyte)(255 >> (test.width % 8));
        }
        entries ~= IconWriteEntry(test.payload, test.width, test.height, padded, 1, stride,
            load(buildPath(corpus, test.name ~ ".rgb")), mask, test.alpha);
    }
    entries ~= IconWriteEntry(IconPayload.png, 256, 256, load(buildPath(corpus, "png256.png")));
    return entries;
}

private IconWriteEntry[] icnsSources(string corpus)
{
    return [
        IconWriteEntry(IconPayload.png, 16, 16, load(buildPath(corpus, "png16.png"))),
        IconWriteEntry(IconPayload.png, 32, 32, load(buildPath(corpus, "png32.png"))),
        IconWriteEntry(IconPayload.png, 32, 32, load(buildPath(corpus, "retina32.png")), 2),
    ];
}

private void checkIco(string corpus, string output)
{
    auto input = load(buildPath(corpus, "mixed.ico"));
    const directory = inspectIcon(input);
    assert(directory.complete && directory.format == F.ico && directory.entries.length == 5);
    assert(probeImageFormat(new MemorySource(input)) == FormatProbeResult(F.ico, FormatProbeStatus.recognized));
    foreach (i, ref fixture; dibCases)
    {
        const previous = directory.entries[i].offset;
        assert(directory.entries[i].index == i && directory.entries[i + 1].offset < previous);
        checkDib(readIconRepresentation(input, i), fixture, corpus);
    }

    const pngSamples = load(buildPath(corpus, "png256.raw"));
    checkPng(readIconRepresentation(input, 4), pngSamples, 256, 1);
    checkPng(readIconRepresentation(load(buildPath(corpus, "unspecified-png.ico")), 0),
        load(buildPath(corpus, "png16.raw")), 16, 1);

    IconReadLimits limits;
    limits.image.maximumPixels = 17 * 13;
    auto owned = readIconRepresentation(input, 0, limits);
    checkDib(owned, dibCases[0], corpus);
    assert(readIconRepresentation(input, 4, limits).error == E.sizeLimit);
    limits.image.maximumOutputBytes = owned.cost.outputBytes - 1;
    assert(readIconRepresentation(input, 0, limits).error == E.sizeLimit);
    limits.image.maximumOutputBytes = owned.cost.outputBytes;
    assert(readIconRepresentation(input, 0, limits).complete);
    limits.maximumEntries = 4;
    assert(inspectIcon(input, limits).error == E.sizeLimit);
    limits.maximumEntries = 5;
    limits.image.maximumScratchBytes = 5 * IconRepresentation.sizeof - 1;
    assert(inspectIcon(input, limits).error == E.sizeLimit);
    limits.image.maximumScratchBytes = 5 * IconRepresentation.sizeof;
    assert(readIconRepresentation(input, 0, limits).complete);
    assert(inspectIcon(input, IconReadLimits(ImageReadLimits(maximumEncodedBytes: input.length - 1))).error
        == E.sizeLimit);
    assert(readIconRepresentation(input, directory.entries.length).error == E.invalidRepresentation);
    input[] = 0;
    checkDib(owned, dibCases[0], corpus);
    assert(directory.entries[4].width == 256);

    checkWrite(F.ico, icoSources(corpus), output, 9);
    const written = load(output);
    foreach (i, ref fixture; dibCases)
        checkDib(readIconRepresentation(written, i), fixture, corpus);
    checkPng(readIconRepresentation(written, 4), pngSamples, 256, 1);

    static immutable ubyte[4] transparent;
    static immutable ubyte[1] mask;
    const unrepresentable = [IconWriteEntry(IconPayload.dib32, 1, 1, transparent[],
        rowStride: 4, andMask: mask[], useAlpha: true)];
    auto sink = new MemorySink;
    assert(writeIcon(sink, F.ico, unrepresentable).error == W.unsupportedRepresentation);
    assert(!sink.data.length);
}

private void checkIcns(string corpus, string directory)
{
    const input = load(buildPath(corpus, "mixed.icns"));
    const inspection = inspectIcon(input);
    assert(inspection.complete && inspection.format == F.icns && inspection.entries.length == 7);
    assert(probeImageFormat(new MemorySource(input)) == FormatProbeResult(F.icns, FormatProbeStatus.recognized));
    const baseline = load(buildPath(corpus, "png16.raw"));
    const normal = load(buildPath(corpus, "png32.raw"));
    const retina = load(buildPath(corpus, "retina32.raw"));
    checkPng(readIconRepresentation(input, 0), baseline, 16, 1, 0x69637034);
    checkPng(readIconRepresentation(input, 4), normal, 32, 1, 0x69637035);
    checkPng(readIconRepresentation(input, 5), retina, 32, 2, 0x69633131);
    assert(normal != retina);
    foreach (i; [1, 2, 3, 6])
    {
        const entry = inspection.entries[i];
        assert(entry.index == i && entry.error == E.unsupportedRepresentation);
        assert(entry.offset > 8 && entry.length != 0 && entry.typeCode != 0);
        const outcome = readIconRepresentation(input, i);
        assert(outcome.error == E.unsupportedRepresentation && outcome.region.data.length == 0);
    }
    assert(inspection.entries[1].width == 16 && inspection.entries[2].width == 16);
    assert(inspection.entries[6].width == 128);
    const legacy = inspectIcon(load(buildPath(corpus, "legacy.icns")));
    assert(legacy.complete && legacy.entries.length == 2);
    foreach (entry; legacy.entries)
        assert(entry.width == 16 && entry.error == E.unsupportedRepresentation);
    assert(inspectIcon(input, IconReadLimits(maximumEntries: 6)).error == E.sizeLimit);

    auto entries = icnsSources(corpus);
    const output = buildPath(directory, "icons-output.icns");
    checkWrite(F.icns, entries, output, 11);
    const encoded = load(output);
    checkPng(readIconRepresentation(encoded, 0), baseline, 16, 1, 0x69637034);
    checkPng(readIconRepresentation(encoded, 1), normal, 32, 1, 0x69637035);
    checkPng(readIconRepresentation(encoded, 2), retina, 32, 2, 0x69633131);

    entries[2].scale = 1;
    auto sink = new MemorySink;
    assert(writeIcon(sink, F.icns, entries).error == W.unsupportedRepresentation && !sink.data.length);
    entries[2].scale = 2;
    entries[2].payload = IconPayload.dib32;
    assert(writeIcon(sink, F.icns, entries).error == W.unsupportedRepresentation && !sink.data.length);
}

private void checkWrite(F format, scope const(IconWriteEntry)[] entries, string path, size_t prefix)
{
    auto sink = new MemorySink;
    const written = writeIcon(sink, format, entries);
    assert(written.complete && written.bytesWritten == sink.data.length, written.error.to!string);
    IconWriteOptions options;
    options.sharedOptions.maximumOutputBytes = written.bytesWritten;
    assert(writeIconFile(path, format, entries, options).complete && load(path) == sink.data);
    --options.sharedOptions.maximumOutputBytes;
    auto untouched = new MemorySink;
    assert(writeIcon(untouched, format, entries, options).error == W.outputLimitExceeded);
    assert(writeIconFile(path, format, entries, options).error == W.outputLimitExceeded && load(path) == sink.data);
    ++options.sharedOptions.maximumOutputBytes;
    assert(!untouched.data.length);
    const shortWrite = writeIcon(new ShortSink, format, entries, options);
    assert(shortWrite.error == W.sinkFailure && shortWrite.bytesWritten == prefix);

    options.hasUnmappedMetadata = true;
    assert(writeIcon(untouched, format, entries, options).error == W.metadataRejected);
    assert(!untouched.data.length);
    options.sharedOptions.metadata = MetadataPolicy.allowLoss;
    assert(writeIcon(untouched, format, entries, options).metadata == MetadataDisposition.discarded);
    options.hasUnmappedMetadata = false;

    options.maximumEntries = entries.length - 1;
    assert(writeIconFile(path, format, entries, options).error == W.outputLimitExceeded);
    options.maximumEntries = entries.length;
    options.sharedOptions.maximumScratchBytes = 0;
    assert(writeIconFile(path, format, entries, options).error == W.outputLimitExceeded);
    assert(load(path) == sink.data);
    options.sharedOptions.maximumScratchBytes = size_t.max;
    auto invalid = entries.dup;
    invalid[$ - 1].payload = IconPayload.unsupported;
    auto rejected = new MemorySink;
    assert(writeIcon(rejected, format, invalid, options).error == W.unsupportedRepresentation);
    assert(!rejected.data.length);
    writefln("%s encoded=%s bytes; %s entries verified", format, written.bytesWritten, entries.length);
}

private void checkErrors(string corpus)
{
    const string[][E] directoryErrors = [
        E.truncatedInput: ["large-count.ico", "past-end.ico", "bad-dir-length.ico", "truncated.ico",
            "short.icns", "large-length.icns", "large-element.icns"],
        E.malformedInput: ["bad-count.ico", "overlap.ico", "in-directory.ico", "reserved.ico",
            "bad-length.icns", "small-element.icns", "empty.icns"],
        E.unsupportedFormat: ["cur.cur"],
    ];
    foreach (kind, names; directoryErrors)
        foreach (name; names)
        {
            const data = load(buildPath(corpus, name));
            const directory = inspectIcon(data);
            assert(directory.error == kind && directory.entries.length == 0, name ~ ": " ~ directory.error.to!string);
            const result = readIconRepresentation(data, 0);
            assert(result.error == kind && result.region.data.length == 0);
            writefln("%s directory -> %s", name, kind);
        }

    const string[][E] entryErrors = [
        E.truncatedInput: ["missing-mask.ico"],
        E.malformedInput: ["bad-height.ico", "bad-png-size.ico", "wrong-size.icns"],
        E.checksumFailure: ["bad-png-crc.ico"],
        E.unsupportedRepresentation: ["legacy-dib.ico", "animated.ico"],
    ];
    foreach (kind, names; entryErrors)
        foreach (name; names)
        {
            const data = load(buildPath(corpus, name));
            const directory = inspectIcon(data);
            assert(directory.complete && directory.entries.length == 1 && directory.entries[0].error == kind,
                name ~ ": " ~ directory.entries[0].error.to!string);
            const result = readIconRepresentation(data, 0);
            assert(result.error == kind && result.region.data.length == 0);
            writefln("%s entry -> %s", name, kind);
        }
    const invalid = readIconRepresentation(load(buildPath(corpus, "bad-index.ico")), 0);
    assert(invalid.error == E.malformedInput && !invalid.region.data.length && !invalid.andMask.length);
}

private void checkGenerated(string corpus, size_t cases, uint seed)
{
    foreach (name; ["small.ico", "small.icns"])
    {
        const original = load(buildPath(corpus, name));
        const limits = IconReadLimits(ImageReadLimits(65_536, 65_536, 65_536, 16_384), 16);
        foreach (length; 0 .. original.length)
            assert(!inspectIcon(original[0 .. length], limits).complete);
        uint state = seed;
        size_t accepted;
        auto input = original.dup;
        foreach (iteration; 0 .. cases)
        {
            input[] = original[];
            state = state * 1664525U + 1013904223U;
            input[(state >> 8) % input.length] ^= cast(ubyte)(1U << (state >> 29));
            const result = readIconRepresentation(input, 0, limits);
            if (result.complete)
            {
                ++accepted;
                assert(result.region.data.length + result.paletteRgb.length + result.andMask.length
                    <= limits.image.maximumOutputBytes);
            }
            else
                assert(!result.region.data.length && !result.andMask.length);
        }
        writefln("file=%s prefixes=%s cases=%s seed=%s decoded=%s rejected=%s",
            name, original.length, cases, seed, accepted, cases - accepted);
    }
}

private void measure(string corpus, string workload)
{
    enum repetitions = 24;
    StopWatch watch;
    ulong checksum;
    size_t bytes;
    if (workload == "ico-write" || workload == "icns-write")
    {
        const format = workload == "ico-write" ? F.ico : F.icns;
        const entries = format == F.ico ? icoSources(corpus) : icnsSources(corpus);
        auto warm = new MemorySink;
        assert(writeIcon(warm, format, entries).complete);
        assert(inspectIcon(warm.data).entries.length == entries.length);
        watch.start();
        foreach (i; 0 .. repetitions)
        {
            auto sink = new MemorySink;
            const result = writeIcon(sink, format, entries);
            assert(result.complete);
            bytes = result.bytesWritten;
            checksum += sink.data[$ - 1];
        }
    }
    else if (workload == "ico-inspect")
    {
        const source = load(buildPath(corpus, "mixed.ico"));
        bytes = source.length;
        assert(inspectIcon(source).entries.length == 5);
        watch.start();
        foreach (i; 0 .. repetitions)
            checksum += inspectIcon(source).entries.length;
    }
    else
    {
        const ico = workload == "ico-dib-read";
        assert(ico || workload == "icns-png-read");
        const source = load(buildPath(corpus, ico ? "mixed.ico" : "bench.icns"));
        const index = ico ? 2 : 1;
        const warm = readIconRepresentation(source, index);
        if (ico)
            checkDib(warm, dibCases[2], corpus);
        else
            checkPng(warm, load(buildPath(corpus, "png512.raw")), 512, 1, 0x69633039);
        watch.start();
        foreach (i; 0 .. repetitions)
        {
            const result = readIconRepresentation(source, index);
            assert(result.complete);
            bytes = result.cost.outputBytes;
            checksum += result.region.data[$ - 1];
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
        checkIco(args[2], args[5]);
        checkIcns(args[2], dirName(args[5]));
        checkErrors(args[2]);
        checkGenerated(args[2], to!size_t(args[3]), to!uint(args[4]));
    }
    else if (args.length == 4 && args[1] == "measure")
        measure(args[2], args[3]);
    else
        return 2;
    return 0;
}
