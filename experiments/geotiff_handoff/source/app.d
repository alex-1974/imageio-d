/** Exercise the released imagery-d I/O facade and retained raster contract. */
module app;

import core.time : seconds;
import std.conv : to;
import std.file : write;
import std.json : JSONValue;
import std.path : buildPath;
import std.string : startsWith;
import imagery.io : materializeUshort, openTiffBestRegion, openTiffRegion,
    RasterMaterializationError, TiffWriteInfo, TiffWriteMetadata, writeClassicTiffFile;
import imageio : ByteOrder, ImageWriteError, ImageWriteOptions, PixelLayout,
    PixelStorage, SampleFormat, TiffDecodeError, inspectLevels;
import transport : ByteSource, FileSource, HttpOptions, HttpSource, MemorySource,
    ObservedSource, ReadError, ReadMetrics;

private enum inset = 2;

int main(string[] args)
{
    if (args.length != 7)
        return 2;

    version (BigEndian)
        static assert(0, "The fixture uses the little-endian imagery UInt16 path");

    const location = args[1];
    const output = args[2];
    const x = args[3].to!size_t;
    const y = args[4].to!size_t;
    const width = args[5].to!size_t;
    const height = args[6].to!size_t;

    HttpSource http;
    ByteSource bytes;
    if (location.startsWith("https://"))
    {
        http = new HttpSource(location, HttpOptions(30.seconds, 10.seconds));
        bytes = http;
    }
    else
        bytes = new FileSource(location);
    auto observed = new ObservedSource(bytes);

    auto levels = inspectLevels(observed);
    assert(levels.ok && levels.levels.length > 1, "expected a base IFD and an overview");
    auto opened = openTiffRegion(observed, x, y, width, height);
    assert(opened.ok, opened.error.to!string);
    const plan = opened.plan;
    assert(plan.levelIndex == 0 && plan.blockCount > 0 && plan.encodedBytes > 0);
    assert(plan.decodedBytes == width * height * ushort.sizeof);
    assert(opened.image.region.originX == x && opened.image.region.originY == y);
    const facts = plan.info;
    assert(facts.header.littleEndian && facts.compression == 8 && facts.predictor == 2);
    assert(facts.tileWidth > 0 && facts.tileLength > 0);
    assert(facts.hasProjectedCrsGeoKey && facts.hasRasterTypeGeoKey);
    assert(facts.geoKeyDirectoryValues.length >= 4);
    assert(facts.rasterTypeGeoKey == 1, "the export adapter requires pixel-is-area");
    assert(facts.modelPixelScale.length == 3 && facts.modelTiepoint.length == 6);
    assert(facts.modelTransformation.length == 0, "the adapter handles scale and tiepoint");
    assert(facts.noDataValue == [ubyte('0'), 0], "the fixture uses native UInt16 NoData=0");

    auto overview = openTiffBestRegion(observed, x, y, width, height,
        levels.levels[1].width, levels.levels[1].height);
    assert(overview.ok, overview.error.to!string);
    const overviewLevel = overview.plan.levelIndex;
    assert(overviewLevel == 1 && overview.plan.blockCount > 0);
    assert(overview.plan.decodedBytes
        == overview.image.region.info.width * overview.image.region.info.height * ushort.sizeof);
    auto overviewInfo = overview.image.region.info;
    auto overviewWrite = writeClassicTiffFile(buildPath(output, "overview.tif"),
        TiffWriteInfo(cast(uint)overviewInfo.width, cast(uint)overviewInfo.height, 1, 2, 0),
        overview.image.region.data, overviewInfo.rowStrideBytes);
    assert(overviewWrite.complete, overviewWrite.error.to!string);

    const metrics = observed.report;
    const provenance = observed.sourceInfo;
    assert(provenance.rangeCapable && provenance.lengthKnown);
    assert(metrics.lastError == ReadError.none && metrics.bytesRead == metrics.requestedBytes);
    assert(metrics.bytesRead < provenance.length && metrics.largestRequest < provenance.length);
    if (http !is null)
        assert(http.responseInfo.statusCode == 206 && metrics.bytesRead < 4 * 1024 * 1024);

    auto invalid = openTiffRegion(observed, facts.width, facts.height, 1, 1);
    assert(!invalid.ok && invalid.error == TiffDecodeError.invalidRegion);
    auto truncated = openTiffRegion(new MemorySource([ubyte('I'), 'I', 42, 0]), 0, 0, 1, 1);
    assert(!truncated.ok && truncated.error == TiffDecodeError.sourceFailure);

    const regionInfo = opened.image.region.info;
    assert(regionInfo.sampleFormat == SampleFormat.u16 && regionInfo.componentCount == 1);
    assert(regionInfo.layout == PixelLayout.interleaved
        && regionInfo.representation.samples.byteOrder == ByteOrder.littleEndian);
    assert(regionInfo.rowStrideBytes == width * ushort.sizeof);
    assert(opened.image.region.storage == PixelStorage.owned);

    auto denied = materializeUshort(opened.image.region, cast(size_t)plan.decodedBytes - 1);
    assert(denied.hasError && denied.error == RasterMaterializationError.resultExceedsBudget);
    auto retained = materializeUshort(opened.image.region, cast(size_t)plan.decodedBytes);
    assert(retained.hasValue, "imagery materialization failed");
    auto lease = retained.value;

    // Overwrite the decoder buffer and release all source handles. The
    // retained raster must still match GDAL when sampled and exported below.
    opened.image.region.data[] = 0xff;
    opened = typeof(opened).init;
    overview = typeof(overview).init;
    observed = null;
    http = null;
    bytes = null;

    auto raster = lease.view;
    assert(width > inset * 2 && height > inset * 2);
    const cropWidth = width - inset * 2;
    const cropHeight = height - inset * 2;
    auto cropped = new ubyte[](cropWidth * cropHeight * ushort.sizeof);
    ulong sum;
    size_t noDataCount;
    foreach (row; 0 .. cropHeight)
        foreach (column; 0 .. cropWidth)
        {
            ushort sample;
            assert(raster.trySample(0, column + inset, row + inset, sample));
            const offset = (row * cropWidth + column) * ushort.sizeof;
            cropped[offset] = cast(ubyte)sample;
            cropped[offset + 1] = cast(ubyte)(sample >> 8);
            sum += sample;
            if (sample == 0)
                ++noDataCount;
        }
    auto outputInfo = TiffWriteInfo(cast(uint)cropWidth, cast(uint)cropHeight, 1, 2, 0);
    const exportPath = buildPath(output, "native-crop.tif");
    auto exportResult = writeClassicTiffFile(exportPath, outputInfo, cropped[],
        cropWidth * ushort.sizeof, metadata: TiffWriteMetadata(facts.noDataValue[0 .. $ - 1]));
    assert(exportResult.complete, exportResult.error.to!string);

    auto deniedExport = writeClassicTiffFile(exportPath, outputInfo, cropped[],
        cropWidth * ushort.sizeof, ImageWriteOptions(maximumOutputBytes: 1));
    assert(!deniedExport.complete && deniedExport.error == ImageWriteError.outputLimitExceeded);

    JSONValue[string] receipt;
    receipt["sourceWidth"] = JSONValue(facts.width);
    receipt["sourceHeight"] = JSONValue(facts.height);
    receipt["sourceBytes"] = JSONValue(provenance.length);
    receipt["epsg"] = JSONValue(facts.projectedCrsGeoKey);
    receipt["rasterType"] = JSONValue(facts.rasterTypeGeoKey);
    receipt["geoKeys"] = JSONValue(facts.geoKeyDirectoryValues);
    receipt["scale"] = JSONValue(facts.modelPixelScale);
    receipt["tiepoint"] = JSONValue(facts.modelTiepoint);
    receipt["noData"] = JSONValue(0);
    receipt["window"] = JSONValue([x, y, width, height]);
    receipt["crop"] = JSONValue([x + inset, y + inset, cropWidth, cropHeight]);
    receipt["sum"] = JSONValue(sum);
    receipt["noDataCount"] = JSONValue(noDataCount);
    receipt["blocks"] = JSONValue(plan.blockCount);
    receipt["tileBytes"] = JSONValue(plan.encodedBytes);
    receipt["overview"] = JSONValue(overviewLevel);
    receipt["requests"] = JSONValue(metrics.requests);
    receipt["bytesRead"] = JSONValue(metrics.bytesRead);
    receipt["largestRequest"] = JSONValue(metrics.largestRequest);
    write(buildPath(output, "handoff.json"), JSONValue(receipt).toPrettyString);
    return 0;
}
