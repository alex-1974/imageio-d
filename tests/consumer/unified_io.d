module unified_io;

import imageio;
import std.file : exists, mkdir, remove, rmdir, tempDir;
import std.path : buildPath;
import std.uuid : randomUUID;
import transport : ByteReader, ByteSink, FileSource, MemorySink, MemorySource,
    ObservedSource, ReadError, ReadFailure, ReadResult, ReadValue, WriteError,
    WriteFailure, WriteLimits, WriteResult;

private final class ShortReader : ByteReader
{
    immutable(ubyte)[] bytes;
    size_t position;
    bool broken;

    this(immutable(ubyte)[] input) @safe { bytes = input; }

    override ReadResult read(scope ubyte[] output) @safe
    {
        if (broken && position >= 18)
            return ReadResult.failure(ReadFailure(ReadError.sourceFailure));
        if (position == bytes.length)
            return ReadResult.failure(ReadFailure(ReadError.endOfSource));
        const count = bytes.length - position < output.length
            ? bytes.length - position : output.length;
        const chunk = count < 3 ? count : 3;
        output[0 .. chunk] = bytes[position .. position + chunk];
        position += chunk;
        return ReadResult.success(ReadValue(chunk));
    }
}

private final class PrefixSink : ByteSink
{
    override WriteResult write(scope const(ubyte)[] input, WriteLimits limits) @safe
    {
        assert(input.length > 4);
        return WriteResult.failure(WriteFailure(WriteError.destinationFailure, 4));
    }
}

private ImageReadOutcome readFromStack(scope const(ubyte)[] encoded) @safe
{
    ubyte[4096] copy;
    copy[0 .. encoded.length] = encoded[];
    return readImage(copy[0 .. encoded.length]);
}

private ImageReadOutcome readSequence(ShortReader reader) @safe
{
    ubyte[4096] scratch;
    auto decoded = readImage(reader, scratch[0 .. reader.bytes.length]);
    scratch[] = 0xff;
    return decoded;
}

// A scoped encoded input or borrowed encode options cannot escape the
// caller's frame. The decoded result itself can escape (readFromStack).
static assert(!__traits(compiles, () @safe {
    ubyte[64] backing;
    scope const(ubyte)[] bytes = backing[];
    inspectImage(bytes);
    return bytes;
}));
static assert(!__traits(compiles, (ByteSink sink) @safe {
    ubyte[1] pixels;
    ubyte[1] keyword;
    scope auto options = ImageEncodeOptions.init;
    options.png.textKeyword = keyword[];
    writeImage(sink, ImageEncodeRequest(ImageFormat.png, 1, 1), pixels[], 1, options);
    return options;
}));

void verifyUnifiedIO() @safe
{
    const directory = buildPath(tempDir(), "imageio-unified-" ~ randomUUID().toString());
    mkdir(directory);
    scope (exit) rmdir(directory);
    const path = buildPath(directory, "encoded-without-extension");
    scope (exit) if (exists(path)) remove(path);

    verifyTiff(path);
    verifyPng(path);
    verifyJpeg(path);
}

private void verifyTiff(string path) @safe
{
    ubyte[40] samples;
    foreach (i; 0 .. samples.length)
        samples[i] = cast(ubyte)(i + 1);
    auto options = ImageEncodeOptions.init;
    options.tiff.rowsPerStrip = 2;

    foreach (format; [ImageFormat.tiff, ImageFormat.bigTiff])
    {
        const request = ImageEncodeRequest(format, 5, 4, 1, 16, ByteOrder.littleEndian);
        auto sink = new MemorySink;
        assert(writeImage(sink, request, samples[], 10, options).complete);
        const info = inspectImage(sink.data);
        assert(info.complete && info.format == format && info.info.width == 5);
        assert(info.info.representation.samples.byteOrder == ByteOrder.littleEndian);
        auto complete = readFromStack(sink.data);
        assert(complete.complete && complete.region.data == samples[]);
        assert(complete.cost.path == ImageReadPath.tiffBlocks && complete.cost.blocksDecoded == 2);
        assert(complete.region.storage == PixelStorage.owned);

        auto observed = new ObservedSource(new MemorySource(sink.data));
        const window = ImageWindow(1, 0, 2, 2);
        auto roi = readImageRegion(observed, window);
        assert(roi.complete && roi.region.originX == 1 && roi.region.data.length == 8);
        assert(roi.region.data == samples[2 .. 6] ~ samples[12 .. 16]);
        assert(roi.cost.blocksDecoded == 1 && roi.cost.decodedBytes == 20
            && roi.cost.encodedBytes == observed.report.bytesRead);
        assert(readImageRegion(sink.data, ImageWindow(5, 0, 1, 1)).error
            == ImageReadError.invalidRegion);
        assert(readImage(sink.data, ImageReadLimits(maximumScratchBytes: 1)).error
            == ImageReadError.sizeLimit);
        assert(readImage(sink.data, ImageReadLimits(maximumOutputBytes: 39)).region.data.length == 0);

        complete.region.data[0] = 170;
        assert(writeImageFile(path, request, complete.region.data, 10, options).complete);
        auto reopened = readImage(path);
        assert(reopened.complete && reopened.region.data == complete.region.data);
        assert(inspectImage(new FileSource(path)).format == format);

        auto reader = new ShortReader(sink.data.idup);
        ubyte[4096] scratch;
        assert(readImage(reader, scratch[]).error == ImageReadError.unsupportedSourceMode);
        assert(reader.position <= 16);
    }
}

private void verifyPng(string path) @safe
{
    ubyte[12] pixels = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
    const request = ImageEncodeRequest(ImageFormat.png, 3, 2, 1, 16, ByteOrder.bigEndian);
    auto options = ImageEncodeOptions.init;
    options.png.textKeyword = cast(const(ubyte)[])"Comment";
    options.png.textValue = cast(const(ubyte)[])"native";
    auto encoded = new MemorySink;
    auto written = writeImage(encoded, request, pixels[], 6, options);
    assert(written.complete && written.metadata == MetadataDisposition.preserved);
    assert(readImage(new MemorySource(encoded.data)).error == ImageReadError.unsupportedSourceMode);

    auto reader = new ShortReader(encoded.data.idup);
    auto data = readSequence(reader);
    assert(data.complete && data.region.data == pixels[]);
    assert(data.region.info.representation.samples.byteOrder == ByteOrder.bigEndian);
    assert(data.cost.path == ImageReadPath.fullImageDecode);
    auto roi = readImageRegion(encoded.data, ImageWindow(1, 0, 1, 2));
    assert(roi.complete && roi.region.data == [ubyte(2), 3, 8, 9]);
    assert(roi.cost.decodedBytes == 12 && roi.cost.outputBytes == 4);

    ubyte[32] small;
    assert(readImage(new ShortReader(encoded.data.idup), small[]).error == ImageReadError.sizeLimit);
    auto broken = new ShortReader(encoded.data.idup);
    broken.broken = true;
    ubyte[4096] scratch;
    assert(readImage(broken, scratch[]).error == ImageReadError.sourceFailure);
    assert(readImage(encoded.data[0 .. $ - 1]).error == ImageReadError.truncatedInput);
    assert(readImage(encoded.data, ImageReadLimits(maximumScratchBytes: 0)).error
        == ImageReadError.sizeLimit);

    data.region.data[3] = 101;
    assert(writeImageFile(path, request, data.region.data, 6, options).complete);
    assert(inspectImage(path, scratch[]).pngColorType == PngColorType.gray);
    auto reread = readImage(path, scratch[]);
    assert(reread.complete && reread.region.data == data.region.data);
    auto partial = writeImage(new PrefixSink, request, pixels[], 6, options);
    assert(!partial.complete && partial.error == ImageWriteError.sinkFailure
        && partial.bytesWritten == 4);

    auto rejected = new MemorySink;
    options.hasUnmappedMetadata = true;
    assert(writeImage(rejected, request, pixels[], 6, options).error
        == ImageWriteError.metadataRejected);
    assert(rejected.data.length == 0);
    options.sharedOptions.metadata = MetadataPolicy.allowLoss;
    options.sharedOptions.maximumOutputBytes = written.bytesWritten;
    auto exact = writeImage(rejected, request, pixels[], 6, options);
    assert(exact.complete && exact.metadata == MetadataDisposition.partiallyPreserved);
    --options.sharedOptions.maximumOutputBytes;
    auto limited = writeImageFile(path, request, pixels[], 6, options);
    assert(!limited.complete && readImage(path, scratch[]).region.data == data.region.data);

    auto palette = ImageEncodeOptions.init;
    palette.png.colorType = PngColorType.palette;
    palette.png.palette = [0, 0, 0, 30, 30, 30, 60, 60, 60, 90, 90, 90];
    auto packed = new MemorySink;
    ubyte[2] indices = [0b0001_1011, 0b0100_0000];
    assert(writeImage(packed, ImageEncodeRequest(ImageFormat.png, 6, 1, 1, 2),
        indices[], 2, palette).complete);
    auto packedRoi = readImageRegion(packed.data, ImageWindow(1, 0, 4, 1));
    assert(packedRoi.complete && packedRoi.region.data == [ubyte(0b0110_1101)]);
    assert(packedRoi.region.info.representation.palette == MetadataState.known);
}

private void verifyJpeg(string path) @safe
{
    ubyte[256] pixels = 65;
    const request = ImageEncodeRequest(ImageFormat.jpeg, 16, 16);
    auto options = ImageEncodeOptions.init;
    options.jpeg.quality = 90;
    options.jpeg.restartInterval = 2;
    auto sink = new MemorySink;
    assert(writeImage(sink, request, pixels[], 16, options).complete);
    ubyte[4096] scratch;
    auto decoded = readImage(new ShortReader(sink.data.idup), scratch[]);
    assert(decoded.complete && decoded.region.planes.length == 1);
    assert(decoded.region.info.layout == PixelLayout.planar);
    foreach (ref pixel; decoded.region.planes[0].data)
    {
        assert(pixel >= 63 && pixel <= 67);
        pixel = 255 - pixel;
    }
    assert(writeImageFile(path, request, decoded.region.planes[0].data, 16, options).complete);
    auto region = readImageRegion(path, ImageWindow(3, 5, 4, 6), scratch[]);
    assert(region.complete && region.cost.path == ImageReadPath.fullImageDecode
        && region.cost.decodedBytes == 256 && region.cost.outputBytes == 24);
    assert(region.region.planes[0].originY == 5);
    foreach (pixel; region.region.planes[0].data)
        assert(pixel >= 187 && pixel <= 193);

    import compression.jpeg : Sampling;
    const rgb = ImageEncodeRequest(ImageFormat.jpeg, 12, 12, 3, 8,
        ByteOrder.notApplicable, SourceModel.rgb);
    ubyte[12 * 12 * 3] input = 100;
    options.jpeg.sampling = Sampling.s420;
    auto colour = new MemorySink;
    assert(writeImage(colour, rgb, input[], 36, options).complete);
    auto full = readImage(colour.data);
    auto odd = readImageRegion(colour.data, ImageWindow(1, 1, 4, 4));
    assert(full.complete && odd.complete && odd.region.planes.length == 3);
    const chroma = odd.region.planes[1];
    assert(chroma.width == 3 && chroma.height == 3);
    assert(chroma.referenceOffsetX == Rational(1, 2) && chroma.referenceOffsetY == Rational(1, 2));
    foreach (y; 0 .. chroma.height)
        assert(chroma.data[y * 3 .. y * 3 + 3] == full.region.planes[1].data[y * 6 .. y * 6 + 3]);
}
