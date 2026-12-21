import dng_writer;
import imageio : ByteOrder, ImageReadError, ImageReadLimits, ImageWriteError, ImageWriteOptions,
    MetadataDisposition, MetadataPolicy, MetadataState, PixelStorage, SampleFormat, SourceModel, readImage;
import raw_probe;
import std.conv : to;
import std.digest : LetterCase, toHexString;
import std.digest.sha : sha256Of;
import std.file : read, write;
import std.path : buildPath;
import std.stdio : writefln;
import std.string : strip;
import transport : ByteSink, MemorySink, WriteLimits, WriteResult, WriteValue;

private alias E = ImageReadError;
private alias W = ImageWriteError;

private ubyte[] load(string corpus, string name)
{
    return cast(ubyte[])read(buildPath(corpus, "camera", name));
}

private struct Case
{
    string name;
    RawKind kind;
    uint width, height, bits, orientation;
}

private immutable Case[] cases = [
    Case("canon-a410.dng", RawKind.dng, 2144, 1560, 10, 1),
    Case("nikon12.nef", RawKind.nikonD3s, 4288, 2844, 12, 1),
    Case("nikon14.nef", RawKind.nikonD3s, 4288, 2844, 14, 1),
    Case("synthetic.dng", RawKind.dng, 65, 49, 16, 6),
];

private final class ShortSink : ByteSink
{
    size_t calls;
    override WriteResult write(scope const(ubyte)[] bytes, WriteLimits limits) @safe
    {
        ++calls;
        return WriteResult.success(WriteValue(11));
    }
}

private RawRead checkNative(string corpus, Case fixture)
{
    auto input = load(corpus, fixture.name);
    auto result = readMosaic(input, fixture.kind);
    assert(result.error == E.none, fixture.name ~ ": " ~ result.error.to!string);
    const info = result.info;
    assert(info.kind == fixture.kind && info.width == fixture.width && info.height == fixture.height);
    assert(info.storedBits == fixture.bits && info.orientation == fixture.orientation);
    assert(info.cfa == [0, 1, 1, 2]);
    assert(result.region.info.sourceModel == SourceModel.unknown);
    assert(result.region.info.sampleFormat == SampleFormat.u16 && result.region.info.componentCount == 1
        && result.region.info.representation.cfa == MetadataState.known
        && result.region.info.representation.samples.byteOrder == ByteOrder.littleEndian
        && result.region.info.rowStrideBytes == info.width * 2 && result.region.storage == PixelStorage.owned);
    input[] = 0;
    const hash = toHexString!(LetterCase.lower)(sha256Of(result.region.data));
    const expected = (cast(string)read(buildPath(corpus, fixture.name ~ ".sha256"))).strip;
    assert(hash[] == expected, fixture.name);
    if (fixture.kind == RawKind.dng)
    {
        assert(info.blackLevel == Rational(31, 1) && info.whiteLevel == 1023);
        assert(info.hasCalibration && info.illuminant == 1 && info.hasActiveArea && info.hasCrop);
        assert(info.colorMatrix[0] == SignedRational(270041, 1_000_000));
        assert(info.asShotNeutral[2] == Rational(1000, 1458));
    }
    else
    {
        assert(!info.hasCalibration && !info.hasActiveArea && !info.hasCrop);
        assert(info.blackLevel == Rational.init && info.whiteLevel == 0);
        auto sink = new MemorySink;
        assert(writeDng(sink, result, ImageWriteOptions(MetadataPolicy.allowLoss)).error
            == W.unsupportedRepresentation);
        assert(sink.data.length == 0);
    }
    writefln("%s native comparison %s", fixture.name, hash);
    return result;
}

private void checkWrite(string output, scope const RawRead pixels)
{
    auto sink = new MemorySink;
    assert(pixels.info.metadataOmitted);
    assert(writeDng(sink, pixels, ImageWriteOptions.init).error == W.metadataRejected);
    assert(!sink.data.length);
    ImageWriteOptions options = ImageWriteOptions(MetadataPolicy.allowLoss);
    const writeResult = writeDng(sink, pixels, options);
    assert(writeResult.complete && writeResult.metadata == MetadataDisposition.partiallyPreserved);
    assert(writeResult.bytesWritten == sink.data.length);

    const written = readMosaic(sink.data, RawKind.dng);
    assert(written.error == E.none && written.region.data == pixels.region.data);
    MosaicInfo info = pixels.info;
    info.storedBits = 16;
    info.metadataOmitted = false;
    assert(written.info == info);
    const tiff = readImage(sink.data);
    assert(tiff.complete && tiff.region.data == pixels.region.data);
    write(output, sink.data);

    options.maximumOutputBytes = writeResult.bytesWritten - 1;
    auto emptySink = new MemorySink;
    assert(writeDng(emptySink, pixels, options).error == W.outputLimitExceeded);
    assert(!emptySink.data.length);
    ++options.maximumOutputBytes;
    auto shortSink = new ShortSink;
    const partial = writeDng(shortSink, pixels, options);
    assert(shortSink.calls == 1 && partial.error == W.sinkFailure && partial.bytesWritten == 11);
    auto retained = new MemorySink;
    const preserve = writeDng(retained, written, ImageWriteOptions.init);
    assert(preserve.complete && preserve.metadata == MetadataDisposition.preserved);
    assert(retained.data == sink.data);
}

// The independently generated control uses a big-endian Classic TIFF IFD at byte 8.
private size_t syntheticEntry(scope const(ubyte)[] input, uint tag) @safe
{
    const count = (cast(uint)input[8] << 8) | input[9];
    foreach (i; 0 .. count)
    {
        const offset = 10 + i * 12;
        if (((cast(uint)input[offset] << 8) | input[offset + 1]) == tag)
            return offset;
    }
    assert(false, "expected fixture tag missing");
}

private void malformedStrips(scope const(ubyte)[] input, ImageReadLimits limits) @safe
{
    auto changed = input.dup;
    const offsets = syntheticEntry(input, 273) + 8;
    uint table;
    foreach (value; input[offsets .. offsets + 4])
        table = (table << 8) | value;
    changed[table .. table + 4] = 0xff;
    assert(readMosaic(changed, RawKind.dng, limits).error == E.truncatedInput);

    changed[] = input[];
    const pattern = syntheticEntry(input, 33422);
    changed[pattern + 1] = cast(ubyte)(33421 & 255);
    assert(readMosaic(changed, RawKind.dng, limits).error == E.malformedInput);
}

private void failures(string corpus, size_t count, uint state)
{
    const excluded = readMosaic(load(corpus, "blackmagic.dng"), RawKind.dng);
    assert(excluded.error == E.unsupportedRepresentation && !excluded.region.data.length);
    assert(readMosaic(load(corpus, "nikon12.nef"), RawKind.dng).error == E.unsupportedFormat);
    auto input = load(corpus, "synthetic.dng");
    const width = cases[$ - 1].width;
    const height = cases[$ - 1].height;
    ImageReadLimits limits;
    limits.maximumEncodedBytes = input.length;
    limits.maximumPixels = width * height;
    limits.maximumOutputBytes = width * height * 2;
    limits.maximumScratchBytes = 0;
    assert(readMosaic(input, RawKind.dng, limits).error == E.none);
    --limits.maximumEncodedBytes;
    assert(readMosaic(input, RawKind.dng, limits).error == E.sizeLimit);
    ++limits.maximumEncodedBytes;
    --limits.maximumPixels;
    assert(readMosaic(input, RawKind.dng, limits).error == E.sizeLimit);
    ++limits.maximumPixels;
    --limits.maximumOutputBytes;
    assert(readMosaic(input, RawKind.dng, limits).error == E.sizeLimit);
    ++limits.maximumOutputBytes;
    malformedStrips(input, limits);
    foreach (length; 0 .. input.length)
    {
        const failed = readMosaic(input[0 .. length], RawKind.dng, limits);
        assert(failed.error != E.none && failed.region.data.length == 0, length.to!string);
    }

    // Only the D probe sees mutated input. The external references receive pinned valid inputs.
    size_t accepted, rejected;
    foreach (i; 0 .. count)
    {
        state = state * 1664525 + 1013904223;
        const index = (state >> 8) % input.length;
        const bit = cast(ubyte)(1u << (state & 7));
        input[index] ^= bit;
        const result = readMosaic(input, RawKind.dng, limits);
        if (result.error == E.none)
        {
            assert(result.region.data.length <= limits.maximumOutputBytes);
            ++accepted;
        }
        else
        {
            assert(!result.region.data.length);
            ++rejected;
        }
        input[index] ^= bit;
    }
    assert(accepted && rejected);
    writefln("mosaic mutations=%s accepted=%s rejected=%s", count, accepted, rejected);
}

int main(string[] args)
{
    if (args.length != 6 || args[1] != "check")
        return 2;
    foreach (ref fixture; cases)
    {
        const decoded = checkNative(args[2], fixture);
        if (fixture.kind == RawKind.dng)
            checkWrite(args[5] ~ (fixture.bits == 16 ? ".synthetic" : ""), decoded);
    }
    failures(args[2], to!size_t(args[3]), to!uint(args[4]));
    return 0;
}
