import imageio;
import std.algorithm.searching : canFind;
import std.conv : to;
import std.datetime.stopwatch : StopWatch;
import std.file : read, write;
import std.path : buildPath;
import std.stdio : writefln;
import transport : ByteSink, MemorySink, WriteLimits, WriteResult, WriteValue;

private alias E = ImageReadError;
private alias W = ImageWriteError;
private alias F = ImageFormat;
private alias V = FormatVariant;
private alias K = MetadataKind;

private enum width = 257;
private enum height = 193;
private enum keyword = cast(const(ubyte)[])"ImageIO";
private enum text = cast(const(ubyte)[])"variant-qualification";

private ubyte[] load(string corpus, string name)
{
    return cast(ubyte[])read(buildPath(corpus, name));
}

private void failedRead(scope const ImageReadOutcome outcome, E expected)
{
    assert(outcome.error == expected, outcome.error.to!string);
    assert(outcome.region.data.length == 0 && outcome.region.planes.length == 0);
}

private void checkMetadata(F format, scope const(ubyte)[] encoded, K kind, scope const(ubyte)[] expected)
{
    MetadataEntry[32] records;
    const directory = inspectImageMetadata(format, encoded, records[]);
    assert(directory.complete, directory.error.to!string);
    assert(directory.fieldState(records[], kind) == MetadataState.known);
    foreach (ref entry; records[0 .. directory.count])
    {
        if (entry.kind != kind)
            continue;
        auto destination = new ubyte[expected.length];
        MetadataEntry[1] selected = [entry];
        auto copy = transferMetadata(encoded, selected[], MetadataTransferPolicy.copy, destination);
        assert(copy.error == W.none && copy.bytesCopied == expected.length && destination == expected);
        return;
    }
    assert(false, "expected metadata missing");
}

private void checkCapabilities()
{
    foreach (direction; [ImageIODirection.read, ImageIODirection.write])
    {
        const png = formatCapabilities(F.png, direction);
        assert(png.supports(V.pngNonInterlaced) && !png.supports(V.pngAdam7));
        const jpeg = formatCapabilities(F.jpeg, direction);
        assert(jpeg.supports(V.jpegBaseline) && !jpeg.supports(V.jpegProgressive)
            && !jpeg.supports(V.jpegCmyk));
        foreach (format; [F.tiff, F.bigTiff])
        {
            const tiff = formatCapabilities(format, direction);
            assert(tiff.supports(V.tiffStrips) && !tiff.supports(V.tiffSubIfdTraversal));
            assert(!tiff.layouts.canFind(FormatPixelLayout.planar) && tiff.bitDepths == [8, 16]);
        }
    }
    const reader = formatCapabilities(F.tiff, ImageIODirection.read);
    const writer = formatCapabilities(F.tiff, ImageIODirection.write);
    assert(reader.metadata.canFind(FormatMetadata.subIfdPresence));
    assert(reader.metadata.canFind(FormatMetadata.geoAffineTags) && !writer.metadata.canFind(FormatMetadata.geoAffineTags));
    assert(writer.metadata.canFind(FormatMetadata.geoKeyDirectory) && writer.metadata.canFind(FormatMetadata.noDataAscii));
    assert(!writer.supports(V.tiffTiles));
    assert(formatCapabilities(F.bigTiff, ImageIODirection.write).supports(V.tiffTiles));
}

private void checkPngGap(string corpus)
{
    foreach (name; ["adam7.png", "adam7-tiny.png"])
    {
        auto image = load(corpus, name);
        const headers = inspectPngRepresentation(image);
        assert(headers.error == E.none && headers.interlace == 1 && headers.colorType == 6);
        assert(inspectImage(image).error == E.unsupportedRepresentation);
        failedRead(readImage(image), E.unsupportedRepresentation);
        failedRead(readImageRegion(image, ImageWindow(0, 0, 1, 1)), E.unsupportedRepresentation);
        checkMetadata(F.png, image, K.text, cast(const(ubyte)[])"ImageIO\0variant-qualification");
        failedRead(readImage(image, ImageReadLimits(image.length - 1)), E.sizeLimit);

        image[29] ^= 1; // IHDR checksum, leaving the interlace flag intact.
        failedRead(readImage(image), E.checksumFailure);
    }
    writefln("Adam7: RGBA8 dimensions and text visible through format-specific inspection; native reads deferred");
}

private void checkJpegGap(string corpus)
{
    const exif = load(corpus, "orientation.exif");
    foreach (name; ["progressive.jpg", "cmyk.jpg"])
    {
        const image = load(corpus, name);
        // The pinned codec skips SOF2 and rejects SOS without a supported frame.
        const error = name == "progressive.jpg" ? E.malformedInput : E.unsupportedRepresentation;
        assert(inspectImage(image).error == error, name);
        failedRead(readImage(image), error);
        failedRead(readImageRegion(image, ImageWindow(0, 0, 1, 1)), error);
        checkMetadata(F.jpeg, image, K.exif, exif);
        failedRead(readImage(image, ImageReadLimits(image.length - 1)), E.sizeLimit);
        const shortImage = readImage(image[0 .. 4]);
        assert(!shortImage.complete && shortImage.region.data.length == 0 && shortImage.region.planes.length == 0);
    }
    auto sink = new MemorySink;
    ubyte[4] cmyk;
    const rejected = writeImage(sink, ImageEncodeRequest(F.jpeg, 1, 1, 4), cmyk[], 4);
    assert(rejected.error == W.unsupportedRepresentation && sink.data.length == 0);
    writefln("JPEG: SOF2 reports malformedInput, Adobe CMYK reports unsupportedRepresentation; EXIF copied exactly");
}

private void checkTiffGap(string corpus)
{
    const expected = load(corpus, "tiff-base.le");
    foreach (name; ["classic", "big"])
    {
        foreach (layout; ["signed16", "float32", "planar"])
        {
            const image = load(corpus, layout ~ "-" ~ name ~ ".tif");
            const inspection = inspectImage(image);
            assert(inspection.complete, layout ~ ": " ~ inspection.error.to!string);
            const samples = inspection.info.representation.samples;
            if (layout == "planar")
                assert(inspection.info.layout == PixelLayout.planar && inspection.info.componentCount == 3);
            else if (layout == "signed16")
                assert(samples.numericType == SampleNumericType.signedInteger && samples.bitDepth == 16);
            else
                assert(samples.numericType == SampleNumericType.floatingPoint && samples.bitDepth == 32);
            assert(samples.byteOrder == ByteOrder.bigEndian);
            failedRead(readImage(image), E.unsupportedRepresentation);
            failedRead(readImageRegion(image, ImageWindow(2, 1, 3, 3)), E.unsupportedRepresentation);
        }

        const image = load(corpus, "subifd-" ~ name ~ ".tif");
        const inspection = inspectImage(image);
        assert(inspection.complete && inspection.tiff.hasSubIfds && inspection.tiff.subIfdCount == 1);
        assert(inspection.info.width == 17 && inspection.info.height == 13);
        const base = readImage(image);
        assert(base.complete && base.region.data == expected);
        const window = readImageRegion(image, ImageWindow(5, 4, 4, 3));
        assert(window.complete && window.cost.path == ImageReadPath.tiffBlocks && window.cost.blocksDecoded == 2);
        foreach (y; 0 .. 3)
        {
            const offset = (cast(size_t)(y + 4) * 17 + 5) * 2;
            assert(window.region.data[8 * y .. 8 * (y + 1)] == expected[offset .. offset + 8]);
        }
        MetadataEntry[64] entries;
        const format = name == "classic" ? F.tiff : F.bigTiff;
        const metadata = inspectImageMetadata(format, image, entries[]);
        assert(metadata.complete && metadata.fieldState(entries[], K.noData) == MetadataState.absent);
        auto limits = ImageReadLimits();
        limits.maximumScratchBytes = 1;
        failedRead(readImage(image, limits), E.sizeLimit);
        auto sink = new MemorySink;
        ubyte[4] floatWord;
        const result = writeImage(sink, ImageEncodeRequest(format, 1, 1, 1, 32, ByteOrder.littleEndian),
            floatWord[], 4);
        assert(result.error == W.unsupportedRepresentation && sink.data.length == 0);
    }
    writefln("Classic/BigTIFF: signed, float and planar reads deferred; tag 330 visible, base and ROI independently verified");
}

private final class ShortSink : ByteSink
{
    size_t calls;
    override WriteResult write(scope const(ubyte)[] bytes, WriteLimits limits) @safe
    {
        ++calls;
        return WriteResult.success(WriteValue(7));
    }
}

private ImageEncodeRequest encodeRequest(F format)
{
    return ImageEncodeRequest(format, width, height, format == F.png ? cast(ubyte)4 : cast(ubyte)1);
}

private ImageEncodeOptions encodeOptions()
{
    ImageEncodeOptions result;
    result.png = PngEncodeOptions(PngColorType.rgba, null, keyword, text);
    result.jpeg.quality = 90;
    return result;
}

private void checkBaseline(string corpus, string output)
{
    foreach (format; [F.png, F.jpeg])
    {
        const isPng = format == F.png;
        const reference = load(corpus, isPng ? "ordinary.png" : "baseline.jpg");
        const pixels = load(corpus, isPng ? "png.rgba" : "jpeg.gray");
        const result = readImage(reference);
        assert(result.complete && result.region.storage == PixelStorage.owned);
        if (isPng)
            assert(result.region.data == pixels);
        else
        {
            assert(result.region.planes.length == 1 && result.region.planes[0].data.length == pixels.length);
            write(output ~ ".plane", result.region.planes[0].data);
        }
        auto limits = ImageReadLimits();
        limits.maximumOutputBytes = pixels.length;
        assert(readImage(reference, limits).complete);
        --limits.maximumOutputBytes;
        failedRead(readImage(reference, limits), E.sizeLimit);
        limits.maximumOutputBytes = pixels.length;
        limits.maximumPixels = width * height - 1;
        failedRead(readImage(reference, limits), E.sizeLimit);

        auto options = encodeOptions();
        const exif = load(corpus, "orientation.exif");
        options.jpeg.metadata.exif = exif;
        auto sink = new MemorySink;
        const request = encodeRequest(format);
        const stride = width * request.components;
        options.hasUnmappedMetadata = true;
        auto rejected = writeImage(sink, request, pixels, stride, options);
        assert(rejected.error == W.metadataRejected && sink.data.length == 0);
        options.sharedOptions.metadata = MetadataPolicy.allowLoss;
        const written = writeImage(sink, request, pixels, stride, options);
        assert(written.complete && written.metadata == MetadataDisposition.partiallyPreserved
            && written.bytesWritten == sink.data.length, format.to!string ~ ": " ~ written.error.to!string);
        const reopened = readImage(sink.data);
        assert(reopened.complete && reopened.region.info.width == width && reopened.region.info.height == height);
        if (isPng)
            assert(reopened.region.data == pixels);
        else
        {
            assert(reopened.region.planes.length == 1 && reopened.region.planes[0].data.length == pixels.length);
            write(output ~ ".roundtrip-plane", reopened.region.planes[0].data);
        }
        write(output ~ (isPng ? "" : ".jpg"), sink.data);

        options.sharedOptions.maximumOutputBytes = written.bytesWritten - 1;
        auto emptySink = new MemorySink;
        assert(writeImage(emptySink, request, pixels, stride, options).error == W.outputLimitExceeded);
        assert(!emptySink.data.length);
        // JPEG preflights a conservative whole-output buffer before encoding.
        options.sharedOptions.maximumOutputBytes = 1024 * 1024;
        auto shortSink = new ShortSink;
        const partial = writeImage(shortSink, request, pixels, stride, options);
        assert(partial.error == W.sinkFailure && partial.bytesWritten == 7 && shortSink.calls == 1);
    }
}

private void checkJpegTile(string corpus, string output)
{
    const pixels = load(corpus, "jpeg.gray");
    enum side = 128;
    const info = TiffTileWriteInfo(side, side, side, side, 1, 1);
    auto sink = new MemorySink;
    const written = writeBigTiffJpegTiles(sink, info, pixels, width);
    assert(written.complete && written.bytesWritten == sink.data.length, written.error.to!string);
    const read = readImage(sink.data);
    assert(read.complete && read.cost.blocksDecoded == 1 && read.region.data.length == side * side);
    write(output ~ ".tile.tif", sink.data);
    write(output ~ ".tile-plane", read.region.data);

    auto limited = new MemorySink;
    auto options = ImageWriteOptions(MetadataPolicy.rejectLoss, written.bytesWritten - 1);
    assert(writeBigTiffJpegTiles(limited, info, pixels, width, options).error == W.outputLimitExceeded);
    assert(limited.data.length == 0);
}

private void mutations(string corpus, size_t count, uint state)
{
    auto input = load(corpus, "adam7.png");
    foreach (length; 0 .. input.length)
    {
        const read = readImage(input[0 .. length]);
        assert(!read.complete && read.region.data.length == 0);
    }
    size_t typedErrors;
    foreach (iteration; 0 .. count)
    {
        state = state * 1664525 + 1013904223;
        const index = (state >> 8) % input.length;
        const mask = cast(ubyte)(1u << (state & 7));
        input[index] ^= mask;
        const result = readImage(F.png, input, ImageReadLimits(input.length, 32 * 1024, 1024, 512));
        assert(!result.complete && result.region.data.length == 0 && result.region.planes.length == 0);
        ++typedErrors;
        input[index] ^= mask;
    }
    writefln("Adam7 mutations=%s typedErrors=%s", count, typedErrors);
}

private void measure(string corpus, string workload)
{
    const isPng = workload == "png-read" || workload == "png-write";
    const isWrite = workload == "png-write" || workload == "jpeg-write";
    assert(isPng || workload == "jpeg-read" || workload == "jpeg-write");
    const reference = load(corpus, isPng ? "ordinary.png" : "baseline.jpg");
    const pixels = load(corpus, isPng ? "png.rgba" : "jpeg.gray");
    const request = encodeRequest(isPng ? F.png : F.jpeg);
    auto options = encodeOptions();
    const exif = load(corpus, "orientation.exif");
    options.jpeg.metadata.exif = exif;
    const stride = width * request.components;
    if (isWrite)
    {
        auto warm = new MemorySink;
        assert(writeImage(warm, request, pixels, stride, options).complete);
    }
    else
        assert(readImage(reference).complete);

    const repetitions = workload == "png-write" ? 3 : 12;
    size_t bytes, checksum;
    StopWatch watch;
    watch.start();
    if (isWrite)
    {
        foreach (i; 0 .. repetitions)
        {
            auto sink = new MemorySink;
            const result = writeImage(sink, request, pixels, stride, options);
            assert(result.complete);
            bytes = result.bytesWritten;
            checksum += sink.data[bytes / 2 + i];
        }
    }
    else
    {
        foreach (i; 0 .. repetitions)
        {
            const result = readImage(reference);
            assert(result.complete);
            const contents = isPng ? result.region.data : result.region.planes[0].data;
            bytes = contents.length;
            checksum += contents[bytes / 2 + i];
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
        checkCapabilities();
        checkPngGap(args[2]);
        checkJpegGap(args[2]);
        checkTiffGap(args[2]);
        checkBaseline(args[2], args[5]);
        checkJpegTile(args[2], args[5]);
        mutations(args[2], to!size_t(args[3]), to!uint(args[4]));
    }
    else if (args.length == 4 && args[1] == "measure")
        measure(args[2], args[3]);
    else
        return 2;
    return 0;
}
