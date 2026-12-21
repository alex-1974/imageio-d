import container_probe;
import imageio.io : ImageReadError, ImageWriteError;
import std.conv : to;
import std.file : read, write;
import std.path : buildPath;
import std.stdio : writefln;
import transport : ByteSink, MemorySink, WriteLimits, WriteResult, WriteValue;

private alias E = ImageReadError;
private alias W = ImageWriteError;

private ubyte[] load(string corpus, string file)
{
    return cast(ubyte[])read(buildPath(corpus, file));
}

private final class ShortSink : ByteSink
{
    uint calls;

    override WriteResult write(scope const(ubyte)[] bytes, WriteLimits limits) @safe
    {
        ++calls;
        return WriteResult.success(WriteValue(7));
    }
}

private void checkHeif(string corpus, string output)
{
    foreach (name; ["heic", "avif10", "avif12"])
    {
        const input = load(corpus, name ~ ".source");
        const result = inspectHeif(input);
        assert(result.error == E.none, name ~ ": " ~ result.error.to!string);
        assert(result.primaryItem == 1 && result.itemCount == 1);
        assert(result.avifBrand == (name != "heic") && result.hevcBrand == (name == "heic"));
        assert(result.primaryType == (name == "heic" ? 0x68766331 : 0x61763031)); // hvc1 / av01
        const range = result.codedItem;
        assert(range.offset > 0 && range.length > 0 && range.length <= input.length - range.offset);
        write(output ~ "." ~ name, input[range.offset .. range.offset + range.length]);

        ProbeLimits limits = ProbeLimits(input.length);
        assert(inspectHeif(input, limits).error == E.none);
        --limits.encodedBytes;
        assert(inspectHeif(input, limits).error == E.sizeLimit);
        limits.encodedBytes = input.length;
        limits.items = 0;
        assert(inspectHeif(input, limits).error == E.sizeLimit);
        limits.items = 1;
        limits.boxes = 4;
        assert(inspectHeif(input, limits).error == E.sizeLimit);
        foreach (length; 0 .. input.length)
        {
            const prefix = inspectHeif(input[0 .. length], ProbeLimits(input.length));
            assert(prefix.error != E.none && prefix.codedItem.length == 0);
        }
    }

    auto extended = load(corpus, "wide.heif");
    const span = inspectHeif(extended);
    assert(span.error == E.none && span.primaryItem == 65537 && span.itemCount == 1);
    assert(extended[span.codedItem.offset .. span.codedItem.offset + span.codedItem.length]
        == cast(const(ubyte)[])"opaque");
    foreach (name; ["external", "derived", "sequence"])
        assert(inspectHeif(load(corpus, name ~ ".heif")).error == E.unsupportedRepresentation, name);
    foreach (name; ["outside", "overflow"])
        assert(inspectHeif(load(corpus, name ~ ".heif")).error == E.malformedInput, name);

    // ftyp major and compatible brands must actually declare an image format.
    const mp4 = cast(const(ubyte)[])"\0\0\0\x14ftypisom\0\0\0\0mp41";
    assert(inspectHeif(mp4).error == E.unsupportedFormat);
}

private void checkJxl(string corpus, string output)
{
    foreach (file, suffix; ["jxl8.raw": "", "jxl12.raw": ".jxl12"])
    {
        const raw = load(corpus, file);
        const info = inspectJxl(raw);
        assert(info.error == E.none && !info.container && info.parts == 1
            && info.contiguous == ByteRange(0, raw.length));

        const exactSize = raw.length + 40;
        auto sink = new MemorySink;
        assert(wrapJxl(sink, raw, exactSize - 1).error == W.outputLimitExceeded);
        assert(wrapJxl(sink, raw[0 .. 2], exactSize).error == W.truncatedInput);
        assert(!sink.data.length);
        const outcome = wrapJxl(sink, raw, exactSize);
        assert(outcome.complete && outcome.bytesWritten == exactSize && sink.data.length == exactSize);
        const envelope = inspectJxl(sink.data);
        assert(envelope.error == E.none && envelope.container && envelope.parts == 1
            && envelope.contiguous == ByteRange(40, raw.length));
        assert(sink.data[40 .. $] == raw);
        assert(wrapJxl(sink, sink.data, exactSize + 40).error == W.unsupportedRepresentation);
        assert(sink.data.length == exactSize);
        write(output ~ suffix, sink.data);
        auto shortSink = new ShortSink;
        const partial = wrapJxl(shortSink, raw, exactSize);
        assert(partial.error == W.sinkFailure && partial.bytesWritten == 7 && shortSink.calls == 1);
        foreach (length; 0 .. sink.data.length)
            assert(inspectJxl(sink.data[0 .. length]).error != E.none);

        auto toEnd = sink.data.dup;
        toEnd[32 .. 36] = 0; // A zero-size top-level box extends to the end of the resource.
        assert(inspectJxl(toEnd).contiguous == envelope.contiguous);
    }
    const split = load(corpus, "split.jxl");
    const fragmented = inspectJxl(split);
    assert(fragmented.error == E.none && fragmented.container && fragmented.fragmented
        && fragmented.parts == 2 && fragmented.metadataBoxes == 1 && !fragmented.contiguous.length);
    assert(fragmented.codestreamBytes == load(corpus, "jxl8.raw").length);
    assert(inspectJxl(split, ProbeLimits(split.length, 4)).error == E.sizeLimit);
    assert(inspectJxl(split, ProbeLimits(split.length - 1)).error == E.sizeLimit);
    auto changed = split.dup;
    changed[43] = 1; // First fragment index must be zero.
    assert(inspectJxl(changed).error == E.malformedInput);
    changed[] = split[];
    changed[44] = 0;
    assert(inspectJxl(changed).error == E.malformedInput); // Magic across fragments is checked.
    changed[] = split[];
    changed[40] = 0x80; // A fragment marked final cannot be followed by another fragment.
    assert(inspectJxl(changed).error == E.malformedInput);
}

private void mutations(string corpus, size_t count, uint state)
{
    auto heif = load(corpus, "avif12.source");
    auto jxl = load(corpus, "split.jxl");
    uint accepts, rejects;
    foreach (i; 0 .. count)
    {
        state = state * 1664525 + 1013904223;
        const doHeif = (i & 1) == 0;
        auto input = doHeif ? heif : jxl;
        const offset = (state >> 8) % input.length;
        const original = input[offset];
        input[offset] ^= cast(ubyte)(1u << (state & 7));
        const limits = ProbeLimits(input.length, 32, 4);
        const heifProbe = doHeif ? inspectHeif(input, limits) : HeifProbe.init;
        const jxlProbe = doHeif ? JxlProbe.init : inspectJxl(input, limits);
        if (heifProbe.error == E.none || jxlProbe.error == E.none)
        {
            const span = heifProbe.codedItem;
            assert(span.offset <= input.length && span.length <= input.length - span.offset);
            assert(jxlProbe.codestreamBytes <= input.length && jxlProbe.parts <= limits.boxes);
            ++accepts;
        }
        else
        {
            assert(!heifProbe.codedItem.length && !jxlProbe.contiguous.length);
            ++rejects;
        }
        input[offset] = original;
    }
    assert(accepts && rejects);
    writefln("container mutations=%s accepted=%s rejected=%s", count, accepts, rejects);
}

int main(string[] args)
{
    if (args.length != 6 || args[1] != "check")
        return 2;
    checkHeif(args[2], args[5]);
    checkJxl(args[2], args[5]);
    mutations(args[2], to!size_t(args[3]), to!uint(args[4]));
    return 0;
}
