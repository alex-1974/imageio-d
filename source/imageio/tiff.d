/**
 * Bounded TIFF inspection, planning and research decoder entry points.
 *
 * The implemented subset is intentionally explicit and incomplete. Callers
 * must inspect the returned error/capability state before using decoded data;
 * no implicit colour or geospatial semantics are applied.
 */
module imageio.tiff;

public import imageio.format : ImageFormat;

import transport : ByteRange, ByteSource, ReadError, ReadLimits, ReadResult;
import imageio.region : ImageRegion, ImageRegionInfo, ImagePlane, ImagePlaneInfo,
    PixelLayout, SampleFormat, ComponentRole, SourceModel, MetadataState,
    SampleSignedness, SourceColorMetadata, ColorMatrix, ColorRange,
    TransferFunction, ColorPrimaries, ByteOrder,
    Rational, unknownPhaseSampling, sampleCenter, ImageRepresentation,
    SampleRepresentation, SampleNumericType, SamplePacking, PixelStorage,
    AlphaInfo, AlphaSignal;
import compression.deflate : InflateWorkspace;
import compression.zlib : inflateZlib;
import compression.packbits : decodePackBits;
import compression.lzw : LzwWorkspace, decodeLzw;
import compression.jpeg : decodeJpeg, decodeJpegPlanes, inspectJpegFrame,
    encodeJpeg, Info, EncodeOptions, Sampling, MutablePlane, Limits,
    ComponentSignal, PixelRegion, RoiPlan, RoiDecodeReport, RestartIndexEntry,
    buildJpegRestartIndex, planJpegPlanesRegion,
    decodeJpegPlanesRegion, decodeJpegPlanesRegionIndexed,
    inspectJpegColorMetadata, MetadataSegment, JpegColorMetadata,
    CompressionByteOrder = ByteOrder, JpegStatus = Status;
import compression.core : DecodeStatus;

/** Minimal technical TIFF header information available without decoding pixels. */
struct TiffHeader
{
    bool littleEndian;
    ushort tiffVersion;
    ulong firstIfdOffset;
    bool bigTiff;
}

package SourceColorMetadata mapJpegColorMetadata(
    JpegColorMetadata source) @safe pure nothrow @nogc
{
    SourceColorMetadata result;
    result.state = cast(MetadataState) source.state;
    result.model = cast(SourceModel) source.model;
    result.modelState = cast(MetadataState) source.modelState;
    result.matrix = cast(ColorMatrix) source.matrix;
    result.matrixState = cast(MetadataState) source.matrixState;
    result.range = cast(ColorRange) source.range;
    result.rangeState = cast(MetadataState) source.rangeState;
    result.transfer = cast(TransferFunction) source.transfer;
    result.transferState = cast(MetadataState) source.transferState;
    result.primaries = cast(ColorPrimaries) source.primaries;
    result.primariesState = cast(MetadataState) source.primariesState;
    result.bitDepth = source.bitDepth;
    result.bitDepthState = cast(MetadataState) source.bitDepthState;
    result.signedness = cast(SampleSignedness) source.signedness;
    result.byteOrder = source.byteOrder == CompressionByteOrder.notApplicable
        ? ByteOrder.unknown : cast(ByteOrder) source.byteOrder;
    return result;
}

private struct TiffTagReference
{
    ushort type;
    ulong count;
    ulong valueOffset;
}

/** Technical tags and sample declarations from one TIFF directory. */
struct TiffImageInfo
{
    TiffHeader header;
    uint width;
    uint height;
    uint samplesPerPixel = 1;
    uint bitsPerSample;
    private TiffTagReference bitsPerSampleValues;
    private TiffTagReference sampleFormatValues;
    private size_t sampleFormatTags;
    private bool unsignedSamples = true;
    uint compression = 1;
    uint photometric;
    uint predictor;
    uint planarConfiguration = 1;
    uint rowsPerStrip;
    uint tileWidth;
    uint tileLength;
    uint tileCount;
    ushort tileOffsetType;
    ushort tileByteCountType;
    /** Technical GeoTIFF presence/count facts; values are not CRS objects. */
    ulong geoKeyDirectoryCount;
    /** Raw GeoKeyDirectoryTag values, grouped as key-directory entries. */
    ushort[] geoKeyDirectoryValues;
    ushort modelTypeGeoKey;
    ushort rasterTypeGeoKey;
    ushort geographicCrsGeoKey;
    ushort projectedCrsGeoKey;
    bool hasModelTypeGeoKey;
    bool hasRasterTypeGeoKey;
    bool hasGeographicCrsGeoKey;
    bool hasProjectedCrsGeoKey;
    ulong modelPixelScaleCount;
    ulong modelTiepointCount;
    ulong modelTransformationCount;
    ulong noDataCount;
    /** Raw ASCII/byte payload of GDAL_NODATA, including any terminator. */
    ubyte[] noDataValue;
    /** Validated raw technical GeoTIFF values, in tag order. */
    double[] modelPixelScale;
    double[] modelTiepoint;
    double[] modelTransformation;
    private TiffTagReference stripOffsets;
    private TiffTagReference stripByteCounts;
    private TiffTagReference tileOffsets;
    private TiffTagReference tileByteCounts;
    private TiffTagReference geoKeyDirectoryRef;
    private TiffTagReference modelPixelScaleValues;
    private TiffTagReference modelTiepointValues;
    private TiffTagReference modelTransformationValues;
    private TiffTagReference noData;
    private TiffTagReference jpegTables;
    /** Whether tag 330 occurs in this directory, even with zero entries.
        This is a raw presence fact, not validation/traversal of child IFDs.
        A consumer restricting input to one directory can reject this flag.
     */
    bool hasSubIfds;
    /** Raw declared entry count of the first SubIFDs tag, or zero if absent.
        No child offsets or overview support are inferred from this count.
     */
    ulong subIfdCount;
    ulong nextIfdOffset;
    ImageRepresentation representation; /// Native source sample declarations.
    private TiffTagReference extraSamples;
    private size_t extraSampleTags;
    private bool paletteTag;
    private bool cfaTag;

    /** Look up a SHORT GeoKey value from GeoKeyDirectoryTag.

        Only inline SHORT values are returned. Keys stored in another TIFF
        tag remain available through the raw directory and are intentionally
        not silently coerced into a CRS or string value.
     */
    bool geoKeyShort(ushort keyId, out ushort value) const @safe pure nothrow @nogc
    {
        value = 0;
        if (geoKeyDirectoryValues.length < 4
            || geoKeyDirectoryValues[3] == 0)
            return false;
        const keyCount = geoKeyDirectoryValues[3];
        if (geoKeyDirectoryValues.length < 4 + keyCount * 4)
            return false;
        foreach (i; 0 .. keyCount)
        {
            const p = 4 + i * 4;
            if (geoKeyDirectoryValues[p] == keyId)
            {
                if (geoKeyDirectoryValues[p + 1] != 0
                    || geoKeyDirectoryValues[p + 2] != 1)
                    return false;
                value = geoKeyDirectoryValues[p + 3];
                return true;
            }
        }
        return false;
    }
}

enum TiffInspectionError : ubyte
{
    none,
    sourceFailure,
    invalidRange,
    truncated,
    invalidByteOrder,
    invalidMagic,
    unsupportedVersion
}

struct FormatDetectionResult
{
    ImageFormat format;
    TiffInspectionError error;

    @property bool ok() const @safe pure nothrow @nogc
    {
        return error == TiffInspectionError.none;
    }
}

struct TiffInspectionResult
{
    TiffInspectionError error;
    TiffHeader header;
    TiffImageInfo info;

    @property bool ok() const @safe pure nothrow @nogc
    {
        return error == TiffInspectionError.none;
    }
}

enum TiffDecodeError : ubyte
{
    none,
    unsupportedFormat,
    invalidRegion,
    unsupportedLayout,
    sourceFailure,
    truncated
}

/** Result of a bounded TIFF ROI decode.

    `bytesRequested` describes encoded source bytes planned for the selected
    strips or tiles. `decodedBytes` is the native result size, and
    `fromNativeBlocks` identifies strip/tile traversal rather than an implicit
    full-image fallback. `levelIndex` and `usedOverview` identify the IFD
    level selected by the caller.
 */
struct TiffDecodeResult
{
    TiffDecodeError error;
    ImageRegion region;
    /** Technical source inspection for the level that produced `region`. */
    TiffImageInfo sourceInfo;
    /** Selected IFD level; level zero is the base image. */
    size_t levelIndex;
    /** True when the caller requested best-level selection and an overview
        level was selected instead of the base level. */
    bool usedOverview;
    /** Encoded source bytes requested for the decoded region. */
    ulong bytesRequested;
    /** Native decoded bytes materialized into the result. */
    ulong decodedBytes;
    /** True when the result was produced by strip/tile-native traversal. */
    bool fromNativeBlocks;

    @property bool ok() const @safe pure nothrow @nogc
    {
        return error == TiffDecodeError.none;
    }
}

struct TiffRegionPlan
{
    TiffImageInfo info;
    size_t levelIndex;
    size_t requestedX;
    size_t requestedY;
    size_t requestedWidth;
    size_t requestedHeight;
    size_t blockCount;
    ulong encodedBytes;
    ulong decodedBytes;

    @property double amplification() const @safe pure nothrow @nogc
    {
        return encodedBytes == 0 ? 0.0
            : cast(double) decodedBytes / cast(double) encodedBytes;
    }
}

struct TiffPlanResult
{
    TiffDecodeError error;
    TiffRegionPlan plan;

    @property bool ok() const @safe pure nothrow @nogc
    {
        return error == TiffDecodeError.none;
    }
}

struct TiffLevelInfo
{
    ulong ifdOffset;
    uint width;
    uint height;
    ulong nextIfdOffset;
}

struct TiffLevelsResult
{
    TiffDecodeError error;
    TiffLevelInfo[] levels;

    @property bool ok() const @safe pure nothrow @nogc
    {
        return error == TiffDecodeError.none;
    }
}

struct TiffLevelSelection
{
    size_t levelIndex;
    TiffLevelInfo level;
}

struct TiffSelectionResult
{
    TiffDecodeError error;
    TiffLevelSelection selection;

    @property bool ok() const @safe pure nothrow @nogc
    {
        return error == TiffDecodeError.none;
    }
}

/** Decode a baseline JPEG byte range into native component planes.
    No YCbCr/RGB conversion or chroma upsampling is performed. */
TiffDecodeResult decodeJpegPlanes(scope const(ubyte)[] encoded)
@safe
{
    JpegStatus status;
    auto region = decodeNativeJpeg(encoded, Limits.init, status);
    return status == JpegStatus.ok ? TiffDecodeResult(TiffDecodeError.none, region)
        : TiffDecodeResult(TiffDecodeError.truncated);
}

package ImageRegion decodeNativeJpeg(scope const(ubyte)[] encoded, Limits limits,
    out JpegStatus status) @safe
{
    auto frame = inspectJpegFrame(encoded, limits);
    status = frame.status;
    if (!frame.ok)
        return ImageRegion.init;
    MetadataSegment[255] metadataSegments;
    auto colorMetadata = inspectJpegColorMetadata(encoded, metadataSegments[], limits);
    status = colorMetadata.status;
    if (!colorMetadata.ok)
        return ImageRegion.init;
    auto width = cast(size_t) frame.info.width;
    auto height = cast(size_t) frame.info.height;
    auto maxH = frame.horizontal[0];
    auto maxV = frame.vertical[0];
    foreach (c; 1 .. frame.info.components)
    {
        if (frame.horizontal[c] > maxH) maxH = frame.horizontal[c];
        if (frame.vertical[c] > maxV) maxV = frame.vertical[c];
    }
    ImagePlane[] planes = new ImagePlane[](frame.info.components);
    MutablePlane[] destinations = new MutablePlane[](frame.info.components);
    foreach (c; 0 .. frame.info.components)
    {
        auto planeWidth = (width * frame.horizontal[c] + maxH - 1) / maxH;
        auto planeHeight = (height * frame.vertical[c] + maxV - 1) / maxV;
        auto bytes = new ubyte[](planeWidth * planeHeight);
        auto role = ComponentRole.generic;
        if (frame.signal == ComponentSignal.jfifYCbCr
            || frame.signal == ComponentSignal.adobeYCbCr)
            role = c == 0 ? ComponentRole.luma
                : c == 1 ? ComponentRole.chromaBlue : ComponentRole.chromaRed;
        auto planeInfo = ImagePlaneInfo(frame.ids[c], frame.horizontal[c],
            frame.vertical[c],
            unknownPhaseSampling(maxH / frame.horizontal[c],
                maxV / frame.vertical[c]), role);
        planeInfo.samples = jpegPlaneRepresentation.samples;
        planes[c] = ImagePlane(planeInfo, planeWidth, planeHeight, 0, 0,
            planeWidth, bytes, Rational.init, Rational.init, PixelStorage.owned);
        destinations[c] = MutablePlane(planes[c].data, planeWidth);
    }
    auto decoded = decodeJpegPlanes(encoded, destinations[], limits);
    status = decoded.status;
    if (!decoded.ok)
        return ImageRegion.init;
    auto info = ImageRegionInfo(width, height, frame.info.components,
        SampleFormat.u8, PixelLayout.planar, 0, 0, 0,
        frame.signal == ComponentSignal.jfifYCbCr
            || frame.signal == ComponentSignal.adobeYCbCr
            ? SourceModel.yCbCr
            : frame.signal == ComponentSignal.adobeRGB ? SourceModel.rgb
            : frame.signal == ComponentSignal.gray ? SourceModel.gray
            : SourceModel.unknown);
    info.colorMetadata = mapJpegColorMetadata(colorMetadata.color);
    info.sourceModel = info.colorMetadata.model;
    info.representation = jpegPlaneRepresentation;
    return ImageRegion(info, 0, 0, null, planes, PixelStorage.owned);
}

/** Decode a JPEG ROI through the bounded fallback path.

    The current baseline codec decodes complete component planes, then crops
    the requested reference-grid window. `region.originX/Y` identify the
    requested source window and each plane origin identifies the corresponding
    source-plane coordinate. This is intentionally observable full-decode
    behaviour; native MCU skipping is a later JPEG gate qualification.
 */
TiffDecodeResult decodeJpegRegion(scope const(ubyte)[] encoded,
    size_t x, size_t y, size_t width, size_t height)
@safe
{
    auto frame = inspectJpegFrame(encoded[]);
    if (!frame.ok)
        return TiffDecodeResult(TiffDecodeError.truncated);
    MetadataSegment[255] metadataSegments;
    auto colorMetadata = inspectJpegColorMetadata(encoded[], metadataSegments[]);
    if (!colorMetadata.ok)
        return TiffDecodeResult(TiffDecodeError.truncated);
    auto plan = planJpegPlanesRegion(frame,
        PixelRegion(x, y, width, height));
    if (!plan.ok)
        return TiffDecodeResult(TiffDecodeError.invalidRegion);

    ImagePlane[] planes = new ImagePlane[](frame.info.components);
    MutablePlane[] destinations = new MutablePlane[](frame.info.components);
    foreach (c; 0 .. frame.info.components)
    {
        auto maxH = frame.horizontal[0];
        auto maxV = frame.vertical[0];
        // Convert the component's sampling factor to its spacing in the
        // reference grid.  The luma component is normally maxH/maxV and thus
        // has spacing one; a 1x1 chroma component in a 4:2:0 frame has spacing
        // two.  Keeping this as an integer ratio preserves odd-crop phase.
        const h = maxH / frame.horizontal[c];
        const v = maxV / frame.vertical[c];
        const planeX = x / h;
        const planeY = y / v;
        const planeWidth = (width + h - 1) / h;
        const planeHeight = (height + v - 1) / v;
        auto bytes = new ubyte[](planeWidth * planeHeight);
        auto role = ComponentRole.generic;
        if (frame.signal == ComponentSignal.jfifYCbCr
            || frame.signal == ComponentSignal.adobeYCbCr)
            role = c == 0 ? ComponentRole.luma
                : c == 1 ? ComponentRole.chromaBlue : ComponentRole.chromaRed;
        auto info = ImagePlaneInfo(frame.ids[c], frame.horizontal[c],
            frame.vertical[c], unknownPhaseSampling(
                maxH / frame.horizontal[c], maxV / frame.vertical[c]), role);
        info.samples = jpegPlaneRepresentation.samples;
        planes[c] = ImagePlane(info, planeWidth, planeHeight,
            planeX, planeY, planeWidth, bytes,
            Rational(cast(long)(x % h), h),
            Rational(cast(long)(y % v), v), PixelStorage.owned);
        destinations[c] = MutablePlane(bytes, planeWidth);
    }

    const pixelCount = cast(ulong) frame.info.width * frame.info.height;
    const mcuCount = ((frame.info.width + frame.horizontal[0] * 8 - 1)
        / (frame.horizontal[0] * 8))
        * ((frame.info.height + frame.vertical[0] * 8 - 1)
        / (frame.vertical[0] * 8));
    RestartIndexEntry[] entries = new RestartIndexEntry[](cast(size_t)mcuCount);
    auto index = buildJpegRestartIndex(encoded[], entries[]);
    auto decoded = index.ok && index.entries != 0
        ? decodeJpegPlanesRegionIndexed(encoded[], PixelRegion(x, y, width, height),
            destinations[], index, entries[], null)
        : decodeJpegPlanesRegion(encoded[], PixelRegion(x, y, width, height),
            destinations[], null);
    if (!decoded.ok)
        return TiffDecodeResult(TiffDecodeError.truncated);

    auto model = frame.signal == ComponentSignal.jfifYCbCr
        || frame.signal == ComponentSignal.adobeYCbCr ? SourceModel.yCbCr
        : frame.signal == ComponentSignal.adobeRGB ? SourceModel.rgb
        : frame.signal == ComponentSignal.gray ? SourceModel.gray
        : SourceModel.unknown;
    auto regionInfo = ImageRegionInfo(width, height, frame.info.components,
        SampleFormat.u8, PixelLayout.planar, 0, 0, 0, model);
    regionInfo.colorMetadata = mapJpegColorMetadata(colorMetadata.color);
    regionInfo.sourceModel = regionInfo.colorMetadata.model;
    regionInfo.representation = jpegPlaneRepresentation;
    return TiffDecodeResult(TiffDecodeError.none,
        ImageRegion(regionInfo, x, y, null, planes, PixelStorage.owned));
}

/**
 * Reads the fixed TIFF header through the general transport contract.
 *
 * This is deliberately limited to technical container inspection. IFD
 * parsing, tile selection, decompression and decoded image regions are
 * separate format-gate work and do not belong in this first transport-backed
 * boundary implementation.
 */
TiffInspectionResult inspectHeader(ByteSource source)
@safe
{
    ubyte[16] bytes;
    auto result = source.read(ByteRange(0, 8), bytes[0 .. 8], ReadLimits(8));
    if (result.hasError)
        return TiffInspectionResult(result.error().kind == ReadError.invalidRange
            ? TiffInspectionError.truncated : mapError(result.error().kind));

    if (bytes[0] == 'I' && bytes[1] == 'I')
    {
        auto tiffVersion = cast(ushort)(bytes[2] | (bytes[3] << 8));
        if (tiffVersion == 43)
        {
            auto extended = source.read(ByteRange(8, 8), bytes[8 .. 16], ReadLimits(8));
            if (extended.hasError)
                return TiffInspectionResult(extended.error().kind == ReadError.invalidRange
                    ? TiffInspectionError.truncated : mapError(extended.error().kind));
            if (read16(bytes[4 .. 6], true) != 8 || read16(bytes[6 .. 8], true) != 0)
                return TiffInspectionResult(TiffInspectionError.invalidMagic);
            return validateHeader(true, tiffVersion, read64(bytes[8 .. 16], true), true);
        }
        auto offset = cast(ulong)(bytes[4] | (bytes[5] << 8)
            | (bytes[6] << 16) | (bytes[7] << 24));
        return validateHeader(true, tiffVersion, offset, false);
    }
    if (bytes[0] == 'M' && bytes[1] == 'M')
    {
        auto tiffVersion = cast(ushort)((bytes[2] << 8) | bytes[3]);
        if (tiffVersion == 43)
        {
            auto extended = source.read(ByteRange(8, 8), bytes[8 .. 16], ReadLimits(8));
            if (extended.hasError)
                return TiffInspectionResult(extended.error().kind == ReadError.invalidRange
                    ? TiffInspectionError.truncated : mapError(extended.error().kind));
            if (read16(bytes[4 .. 6], false) != 8 || read16(bytes[6 .. 8], false) != 0)
                return TiffInspectionResult(TiffInspectionError.invalidMagic);
            return validateHeader(false, tiffVersion, read64(bytes[8 .. 16], false), true);
        }
        auto offset = cast(ulong)((bytes[4] << 24) | (bytes[5] << 16)
            | (bytes[6] << 8) | bytes[7]);
        return validateHeader(false, tiffVersion, offset, false);
    }
    return TiffInspectionResult(TiffInspectionError.invalidByteOrder);
}

/** Legacy TIFF-only detection. Both classic TIFF and BigTIFF return
    $(D ImageFormat.tiff). Use $(D probeImageFormat) for neutral detection. */
FormatDetectionResult detectFormat(ByteSource source)
@safe
{
    auto header = inspectHeader(source);
    if (header.ok)
        return FormatDetectionResult(ImageFormat.tiff, TiffInspectionError.none);
    if (header.error == TiffInspectionError.invalidByteOrder
        || header.error == TiffInspectionError.invalidMagic)
        return FormatDetectionResult(ImageFormat.unknown, TiffInspectionError.none);
    return FormatDetectionResult(ImageFormat.unknown, header.error);
}

// Counts variable allocations before requesting them. The neutral API keeps
// the sticky limit outcome separate from legacy TIFF-specific errors.
package struct TiffScratch
{
    size_t remaining;
    bool exceeded;
    size_t blocksDecoded;
    ulong blockBytesDecoded;
}

private bool reserve(scope TiffScratch* budget, size_t bytes) @safe pure nothrow @nogc
{
    if (budget is null)
        return true;
    if (bytes > budget.remaining)
    {
        budget.exceeded = true;
        return false;
    }
    budget.remaining -= bytes;
    return true;
}

/** Read and validate the first TIFF IFD using bounded range reads. */
TiffInspectionResult inspect(ByteSource source) @safe
{
    return inspectTiff(source, null);
}

package TiffInspectionResult inspectTiff(ByteSource source, scope TiffScratch* scratch) @safe
{
    auto headerResult = inspectHeader(source);
    if (!headerResult.ok)
        return TiffInspectionResult(headerResult.error);
    return inspectIfd(source, headerResult.header,
        headerResult.header.firstIfdOffset, scratch);
}

private TiffInspectionResult inspectIfd(ByteSource source, TiffHeader header,
    ulong ifdOffset, scope TiffScratch* scratch = null)
@safe
{
    if (header.bigTiff)
        return inspectBigIfd(source, header, ifdOffset, scratch);
    ubyte[2] countBytes;
    auto countResult = source.read(ByteRange(ifdOffset, 2), countBytes[], ReadLimits(2));
    if (countResult.hasError)
        return TiffInspectionResult(countResult.error().kind == ReadError.invalidRange
            ? TiffInspectionError.truncated : mapError(countResult.error().kind));

    auto count = read16(countBytes[], header.littleEndian);
    if (count > (size_t.max - 6) / 12)
        return TiffInspectionResult(TiffInspectionError.invalidRange);

    auto length = 2 + cast(size_t) count * 12 + 4;
    auto offset = cast(ulong) ifdOffset;
    if (!reserve(scratch, length))
        return TiffInspectionResult(TiffInspectionError.invalidRange);
    ubyte[] ifd = new ubyte[](length);
    auto ifdResult = source.read(ByteRange(offset, length), ifd[], ReadLimits(length));
    if (ifdResult.hasError)
        return TiffInspectionResult(ifdResult.error().kind == ReadError.invalidRange
            ? TiffInspectionError.truncated : mapError(ifdResult.error().kind));

    TiffImageInfo info;
    info.header = header;
    foreach (i; 0 .. count)
    {
        auto p = 2 + cast(size_t) i * 12;
        auto tag = read16(ifd[p .. p + 2], info.header.littleEndian);
        auto type = read16(ifd[p + 2 .. p + 4], info.header.littleEndian);
        auto elements = read32(ifd[p + 4 .. p + 8], info.header.littleEndian);
        auto value = read32(ifd[p + 8 .. p + 12], info.header.littleEndian);
        auto reference = TiffTagReference(type, elements, value);
        auto scalar = scalarValue(type, elements, value, info.header.littleEndian);
        switch (tag)
        {
            case 256: info.width = scalar; break;
            case 257: info.height = scalar; break;
            case 258:
                info.bitsPerSample = scalar;
                info.bitsPerSampleValues = reference;
                break;
            case 259: info.compression = scalar; break;
            case 262: info.photometric = scalar; break;
            case 277: info.samplesPerPixel = scalar; break;
            case 278: info.rowsPerStrip = scalar; break;
            case 284: info.planarConfiguration = scalar; break;
            case 317: info.predictor = scalar; break;
            case 330:
                if (!info.hasSubIfds) info.subIfdCount = elements;
                info.hasSubIfds = true;
                break;
            case 320: info.paletteTag = true; break;
            case 33421, 33422: info.cfaTag = true; break;
            case 338: info.extraSamples = reference; ++info.extraSampleTags; break;
            case 339: info.sampleFormatValues = reference; ++info.sampleFormatTags; break;
            case 322: info.tileWidth = scalar; break;
            case 323: info.tileLength = scalar; break;
            case 273: info.stripOffsets = reference; break;
            case 279: info.stripByteCounts = reference; break;
            case 324:
                info.tileOffsets = reference;
                info.tileCount = elements;
                info.tileOffsetType = type;
                break;
            case 325:
                info.tileByteCounts = reference;
                info.tileByteCountType = type;
                break;
            case 33550: info.modelPixelScaleCount = elements; info.modelPixelScaleValues = reference; break;
            case 33922: info.modelTiepointCount = elements; info.modelTiepointValues = reference; break;
            case 34264: info.modelTransformationCount = elements; info.modelTransformationValues = reference; break;
            case 34735: info.geoKeyDirectoryRef = reference; info.geoKeyDirectoryCount = elements; break;
            case 42113: info.noData = reference; info.noDataCount = elements; break;
            case 347: info.jpegTables = reference; break;
            default: break;
        }
    }
    auto nextOffsetPosition = 2 + cast(size_t) count * 12;
    info.nextIfdOffset = read32(
        ifd[nextOffsetPosition .. nextOffsetPosition + 4],
        info.header.littleEndian);
    if (info.width == 0 || info.height == 0 || info.samplesPerPixel == 0)
        return TiffInspectionResult(TiffInspectionError.invalidMagic);
    if (!populateComponentBits(source, info, scratch) || !populateRepresentation(source, info, scratch))
        return TiffInspectionResult(TiffInspectionError.truncated);
    if (info.bitsPerSample != 0 && info.bitsPerSample != 8
        && info.bitsPerSample != 16 && info.bitsPerSample != 32)
        return TiffInspectionResult(TiffInspectionError.unsupportedVersion);
    if (!populateGeoTechnical(source, info, scratch))
        return TiffInspectionResult(TiffInspectionError.truncated);
    return TiffInspectionResult(TiffInspectionError.none, info.header, info);
}

private TiffInspectionResult inspectBigIfd(ByteSource source, TiffHeader header,
    ulong ifdOffset, scope TiffScratch* scratch)
@safe
{
    ubyte[8] countBytes;
    auto countResult = source.read(ByteRange(ifdOffset, 8), countBytes[], ReadLimits(8));
    if (countResult.hasError)
        return TiffInspectionResult(countResult.error().kind == ReadError.invalidRange
            ? TiffInspectionError.truncated : mapError(countResult.error().kind));
    auto count = read64(countBytes[], header.littleEndian);
    if (count > (size_t.max - 16) / 20)
        return TiffInspectionResult(TiffInspectionError.invalidRange);
    auto length = 8 + cast(size_t) count * 20 + 8;
    if (!reserve(scratch, length))
        return TiffInspectionResult(TiffInspectionError.invalidRange);
    ubyte[] ifd = new ubyte[](length);
    auto ifdResult = source.read(ByteRange(ifdOffset, length), ifd[], ReadLimits(length));
    if (ifdResult.hasError)
        return TiffInspectionResult(ifdResult.error().kind == ReadError.invalidRange
            ? TiffInspectionError.truncated : mapError(ifdResult.error().kind));

    TiffImageInfo info;
    info.header = header;
    foreach (i; 0 .. cast(size_t) count)
    {
        auto p = 8 + i * 20;
        auto tag = read16(ifd[p .. p + 2], header.littleEndian);
        auto type = read16(ifd[p + 2 .. p + 4], header.littleEndian);
        auto elements = read64(ifd[p + 4 .. p + 12], header.littleEndian);
        auto value = read64(ifd[p + 12 .. p + 20], header.littleEndian);
        auto reference = TiffTagReference(type, elements, value);
        auto scalar = scalarValue64(type, elements, value, header.littleEndian);
        switch (tag)
        {
            case 256: info.width = cast(uint) scalar; break;
            case 257: info.height = cast(uint) scalar; break;
            case 258: info.bitsPerSample = cast(uint) scalar; info.bitsPerSampleValues = reference; break;
            case 259: info.compression = cast(uint) scalar; break;
            case 262: info.photometric = cast(uint) scalar; break;
            case 277: info.samplesPerPixel = cast(uint) scalar; break;
            case 278: info.rowsPerStrip = cast(uint) scalar; break;
            case 284: info.planarConfiguration = cast(uint) scalar; break;
            case 317: info.predictor = cast(uint) scalar; break;
            case 330:
                if (!info.hasSubIfds) info.subIfdCount = elements;
                info.hasSubIfds = true;
                break;
            case 320: info.paletteTag = true; break;
            case 33421, 33422: info.cfaTag = true; break;
            case 338: info.extraSamples = reference; ++info.extraSampleTags; break;
            case 339: info.sampleFormatValues = reference; ++info.sampleFormatTags; break;
            case 322: info.tileWidth = cast(uint) scalar; break;
            case 323: info.tileLength = cast(uint) scalar; break;
            case 273: info.stripOffsets = reference; break;
            case 279: info.stripByteCounts = reference; break;
            case 324: info.tileOffsets = reference; info.tileCount = cast(uint) elements; info.tileOffsetType = type; break;
            case 325: info.tileByteCounts = reference; info.tileByteCountType = type; break;
            case 33550: info.modelPixelScaleCount = elements; info.modelPixelScaleValues = reference; break;
            case 33922: info.modelTiepointCount = elements; info.modelTiepointValues = reference; break;
            case 34264: info.modelTransformationCount = elements; info.modelTransformationValues = reference; break;
            case 34735: info.geoKeyDirectoryRef = reference; info.geoKeyDirectoryCount = elements; break;
            case 42113: info.noData = reference; info.noDataCount = elements; break;
            case 347: info.jpegTables = reference; break;
            default: break;
        }
    }
    auto nextPosition = 8 + cast(size_t) count * 20;
    info.nextIfdOffset = read64(ifd[nextPosition .. nextPosition + 8], header.littleEndian);
    if (info.width == 0 || info.height == 0 || info.samplesPerPixel == 0)
        return TiffInspectionResult(TiffInspectionError.invalidMagic);
    if (!populateComponentBits(source, info, scratch) || !populateRepresentation(source, info, scratch))
        return TiffInspectionResult(TiffInspectionError.truncated);
    if (info.bitsPerSample != 0 && info.bitsPerSample != 8
        && info.bitsPerSample != 16 && info.bitsPerSample != 32)
        return TiffInspectionResult(TiffInspectionError.unsupportedVersion);
    if (!populateGeoTechnical(source, info, scratch))
        return TiffInspectionResult(TiffInspectionError.truncated);
    return TiffInspectionResult(TiffInspectionError.none, info.header, info);
}

/**
 * Decode a bounded ROI from the first uncompressed, single-band strip.
 *
 * This deliberately narrow decoder gate provides a complete typed
 * transport-to-pixels path. It rejects compression and tiled layouts until
 * their independent format gates pass.
 */
TiffDecodeResult decodeRegion(ByteSource source, size_t x, size_t y,
    size_t width, size_t height)
@safe
{
    auto inspection = inspect(source);
    if (!inspection.ok)
        return TiffDecodeResult(TiffDecodeError.sourceFailure);
    auto decoded = decodeInfo(source, inspection.info, x, y, width, height);
    decoded.sourceInfo = inspection.info;
    decoded.levelIndex = 0;
    auto planned = planRegion(source, x, y, width, height);
    if (planned.ok)
    {
        decoded.bytesRequested = planned.plan.encodedBytes;
        decoded.decodedBytes = planned.plan.decodedBytes;
        decoded.fromNativeBlocks = planned.plan.blockCount != 0;
    }
    return decoded;
}

/** Decode a bounded ROI from a caller-selected classic-TIFF IFD level. */
TiffDecodeResult decodeRegionAtLevel(ByteSource source, size_t levelIndex,
    size_t x, size_t y, size_t width, size_t height)
@safe
{
    auto levels = inspectLevels(source);
    if (!levels.ok || levelIndex >= levels.levels.length)
        return TiffDecodeResult(TiffDecodeError.invalidRegion);
    auto header = inspectHeader(source);
    if (!header.ok)
        return TiffDecodeResult(TiffDecodeError.sourceFailure);
    auto level = inspectIfd(source, header.header,
        levels.levels[levelIndex].ifdOffset);
    if (!level.ok)
        return TiffDecodeResult(TiffDecodeError.sourceFailure);
    auto decoded = decodeInfo(source, level.info, x, y, width, height);
    decoded.sourceInfo = level.info;
    decoded.levelIndex = levelIndex;
    auto planned = planRegionAtLevel(source, levelIndex, x, y, width, height);
    if (planned.ok)
    {
        decoded.bytesRequested = planned.plan.encodedBytes;
        decoded.decodedBytes = planned.plan.decodedBytes;
        decoded.fromNativeBlocks = planned.plan.blockCount != 0;
    }
    return decoded;
}

/** Select an overview for a requested output size and decode its scaled ROI. */
TiffDecodeResult decodeRegionAtBestLevel(ByteSource source, size_t x, size_t y,
    size_t width, size_t height, size_t targetWidth, size_t targetHeight)
@safe
{
    auto levels = inspectLevels(source);
    if (!levels.ok || levels.levels.length == 0)
        return TiffDecodeResult(TiffDecodeError.sourceFailure);
    auto selected = selectLevel(levels.levels, targetWidth, targetHeight);
    if (!selected.ok)
        return TiffDecodeResult(selected.error);
    auto base = levels.levels[0];
    auto level = selected.selection.level;
    if (x > base.width || y > base.height || width > base.width - x
        || height > base.height - y)
        return TiffDecodeResult(TiffDecodeError.invalidRegion);
    auto scaledX = cast(size_t)((cast(ulong) x * level.width) / base.width);
    auto scaledY = cast(size_t)((cast(ulong) y * level.height) / base.height);
    auto scaledRight = cast(size_t)(((cast(ulong) (x + width) * level.width)
        + base.width - 1) / base.width);
    auto scaledBottom = cast(size_t)(((cast(ulong) (y + height) * level.height)
        + base.height - 1) / base.height);
    if (scaledRight <= scaledX || scaledBottom <= scaledY)
        return TiffDecodeResult(TiffDecodeError.invalidRegion);
    auto decoded = decodeRegionAtLevel(source, selected.selection.levelIndex,
        scaledX, scaledY, scaledRight - scaledX, scaledBottom - scaledY);
    decoded.usedOverview = selected.selection.levelIndex != 0;
    return decoded;
}

package TiffDecodeResult decodeInfo(ByteSource source, TiffImageInfo info,
    size_t x, size_t y, size_t width, size_t height, scope TiffScratch* scratch = null)
@safe
{
    if (width == 0 || height == 0 || x > info.width || y > info.height
        || width > info.width - x || height > info.height - y)
        return TiffDecodeResult(TiffDecodeError.invalidRegion);
    if ((info.compression != 1 && info.compression != 5
        && info.compression != 6 && info.compression != 7
        && info.compression != 8 && info.compression != 32773)
        || !info.unsignedSamples || info.samplesPerPixel == 0
        || info.samplesPerPixel > 4 || (info.bitsPerSample != 8
            && info.bitsPerSample != 16) || info.planarConfiguration != 1
        || (info.stripOffsets.count == 0 && info.tileOffsets.count == 0)
        || (info.stripOffsets.count != 0 && info.tileOffsets.count != 0))
        return TiffDecodeResult(TiffDecodeError.unsupportedLayout);

    auto bytesPerSample = info.bitsPerSample / 8;
    auto samplesPerPixel = cast(size_t) info.samplesPerPixel;
    if (samplesPerPixel > size_t.max / bytesPerSample)
        return TiffDecodeResult(TiffDecodeError.invalidRegion);
    auto bytesPerPixel = samplesPerPixel * bytesPerSample;
    if (bytesPerPixel > size_t.max / cast(size_t) info.width)
        return TiffDecodeResult(TiffDecodeError.invalidRegion);
    auto bytesPerRow = cast(size_t) info.width * bytesPerPixel;
    if (bytesPerRow > size_t.max / cast(size_t) info.height
        || width > size_t.max / height
        || width * height > size_t.max / bytesPerPixel)
        return TiffDecodeResult(TiffDecodeError.invalidRegion);

    if (info.tileOffsets.count != 0)
        return decodeTiled(source, info, x, y, width, height, bytesPerPixel, scratch);

    if (info.stripByteCounts.count != info.stripOffsets.count
        || info.rowsPerStrip == 0)
        return TiffDecodeResult(TiffDecodeError.unsupportedLayout);
    auto output = new ubyte[](width * height * bytesPerPixel);
    auto jpegTables = readTagBytes(source, info.jpegTables,
        info.header.littleEndian, info.header.bigTiff, 1, scratch);
    if (info.jpegTables.count != 0 && jpegTables.length == 0)
        return TiffDecodeResult(TiffDecodeError.sourceFailure);
    auto offsets = readLongValues(source, info.stripOffsets, info.header.littleEndian, info.header.bigTiff, scratch);
    auto byteCounts = readLongValues(source, info.stripByteCounts, info.header.littleEndian, info.header.bigTiff, scratch);
    if (offsets.length != info.stripOffsets.count
        || byteCounts.length != info.stripByteCounts.count)
        return TiffDecodeResult(TiffDecodeError.sourceFailure);

    const lastRow = y + height;
    const firstStrip = y / info.rowsPerStrip;
    const lastStrip = (lastRow - 1) / info.rowsPerStrip;
    foreach (strip; firstStrip .. lastStrip + 1)
    {
        if (strip >= offsets.length)
            return TiffDecodeResult(TiffDecodeError.truncated);
        const firstRow = strip * info.rowsPerStrip;
        const remainingRows = info.height - firstRow;
        const stripRows = info.rowsPerStrip < remainingRows ? info.rowsPerStrip : remainingRows;
        const stripBytes = stripRows * bytesPerRow;
        if (info.compression == 1 && byteCounts[strip] < stripBytes)
            return TiffDecodeResult(TiffDecodeError.truncated);
        const encodedCount = info.compression == 1 ? stripBytes : byteCounts[strip];
        if (encodedCount == 0 || encodedCount > size_t.max
            || !reserve(scratch, cast(size_t)encodedCount) || !reserve(scratch, stripBytes))
            return TiffDecodeResult(TiffDecodeError.truncated);
        const encodedBytes = cast(size_t)encodedCount;
        auto encoded = new ubyte[](encodedBytes);
        auto read = source.read(ByteRange(offsets[strip], encodedBytes), encoded[],
            ReadLimits(encodedBytes));
        if (!read.hasValue || read.value.bytesRead != encodedBytes)
            return TiffDecodeResult(read.hasError
                ? TiffDecodeError.sourceFailure : TiffDecodeError.truncated);
        auto payload = new ubyte[](stripBytes);
        if (!decodePayload(info.compression, encoded[], payload[],
            info.width, stripRows, samplesPerPixel, jpegTables[], scratch))
            return TiffDecodeResult(TiffDecodeError.truncated);
        if (scratch !is null)
        {
            ++scratch.blocksDecoded;
            scratch.blockBytesDecoded += stripBytes;
        }
        if (info.predictor == 2)
            applyPredictor(payload, info.width, stripRows,
                bytesPerPixel, info.bitsPerSample / 8, info.header.littleEndian);
        else if (info.predictor != 0 && info.predictor != 1)
            return TiffDecodeResult(TiffDecodeError.unsupportedLayout);

        const start = y > firstRow ? y : firstRow;
        const end = lastRow < firstRow + stripRows ? lastRow : firstRow + stripRows;
        foreach (row; start .. end)
        {
            const sourceStart = (row - firstRow) * bytesPerRow + x * bytesPerPixel;
            const destinationStart = (row - y) * width * bytesPerPixel;
            output[destinationStart .. destinationStart + width * bytesPerPixel] =
                payload[sourceStart .. sourceStart + width * bytesPerPixel];
        }
    }
    auto format = info.bitsPerSample == 8 ? SampleFormat.u8 : SampleFormat.u16;
    auto description = ImageRegionInfo(width, height, info.samplesPerPixel,
        format, PixelLayout.interleaved, width * bytesPerPixel,
        bytesPerPixel, 0);
    description.representation = info.representation;
    return TiffDecodeResult(TiffDecodeError.none,
        ImageRegion(description, x, y, output, null, PixelStorage.owned));
}

private bool decodePayload(uint compression, scope const(ubyte)[] encoded,
    scope ubyte[] decoded, size_t width, size_t height, size_t components,
    scope const(ubyte)[] jpegTables = null, scope TiffScratch* scratch = null)
@safe
{
    final switch (compression)
    {
    case 1:
        if (encoded.length < decoded.length)
            return false;
        decoded[] = encoded[0 .. decoded.length];
        return true;
    case 5:
        LzwWorkspace workspace;
        auto result = decodeLzw(encoded, decoded, workspace);
        return result.status == DecodeStatus.done && result.produced == decoded.length;
    case 8:
        InflateWorkspace workspace;
        auto result = inflateZlib(encoded, decoded, workspace);
        return result.status == DecodeStatus.done && result.produced == decoded.length;
    case 32773:
        auto result = decodePackBits(encoded, decoded);
        return result.status == DecodeStatus.done && result.produced == decoded.length;
    case 6, 7:
        if (decoded.length != width * height * components)
            return false;
        if (encoded.length > size_t.max - jpegTables.length
            || !reserve(scratch, encoded.length + jpegTables.length))
            return false;
        auto jpeg = composeJpeg(jpegTables, encoded);
        if (components == 1)
        {
            auto result = decodeJpeg(jpeg[], decoded, width,
                Limits(64 * 1024 * 1024, cast(ulong) width * height));
            return result.ok && result.written == decoded.length;
        }
        if (components != 3)
            return false;
        auto frame = inspectJpegFrame(jpeg[]);
        if (!frame.ok || frame.info.components != 3)
            return false;
        foreach (c; 0 .. 3)
            if (frame.horizontal[c] != 1 || frame.vertical[c] != 1)
                return false;
        if (!reserve(scratch, (ubyte[]).sizeof * 3)
            || !reserve(scratch, decoded.length))
            return false;
        auto planes = new ubyte[][3];
        foreach (ref plane; planes)
            plane = new ubyte[](width * height);
        MutablePlane[3] destinations;
        foreach (c; 0 .. 3)
            destinations[c] = MutablePlane(planes[c], width);
        auto result = decodeJpegPlanes(jpeg[], destinations[],
            Limits(64 * 1024 * 1024, cast(ulong) width * height));
        if (!result.ok)
            return false;
        foreach (pixel; 0 .. width * height)
            foreach (component; 0 .. 3)
                decoded[pixel * 3 + component] = planes[component][pixel];
        return true;
    }
}

private ubyte[] composeJpeg(scope const(ubyte)[] tables,
    scope const(ubyte)[] encoded)
@safe
{
    if (tables.length == 0)
        return encoded.dup;
    if (tables.length >= 2 && encoded.length >= 2
        && tables[0] == 0xff && tables[1] == 0xd8
        && encoded[0] == 0xff && encoded[1] == 0xd8)
    {
        auto end = tables.length;
        if (end >= 2 && tables[end - 2] == 0xff && tables[end - 1] == 0xd9)
            end -= 2;
        auto result = new ubyte[](end + encoded.length - 2);
        result[0 .. end] = tables[0 .. end];
        result[end .. $] = encoded[2 .. $];
        return result;
    }
    return encoded.dup;
}

/** Plan the bounded strip/tile reads for a region without decoding pixels. */
TiffPlanResult planRegion(ByteSource source, size_t x, size_t y,
    size_t width, size_t height)
@safe
{
    auto inspection = inspect(source);
    if (!inspection.ok)
        return TiffPlanResult(TiffDecodeError.sourceFailure);
    return planInfo(source, inspection.info, 0, x, y, width, height);
}

/** Plan a region against a caller-selected IFD level. */
TiffPlanResult planRegionAtLevel(ByteSource source, size_t levelIndex,
    size_t x, size_t y, size_t width, size_t height)
@safe
{
    auto levels = inspectLevels(source);
    if (!levels.ok || levelIndex >= levels.levels.length)
        return TiffPlanResult(TiffDecodeError.invalidRegion);
    auto header = inspectHeader(source);
    if (!header.ok)
        return TiffPlanResult(TiffDecodeError.sourceFailure);
    auto level = inspectIfd(source, header.header, levels.levels[levelIndex].ifdOffset);
    if (!level.ok)
        return TiffPlanResult(TiffDecodeError.sourceFailure);
    return planInfo(source, level.info, levelIndex, x, y, width, height);
}

private TiffPlanResult planInfo(ByteSource source, TiffImageInfo info,
    size_t levelIndex, size_t x, size_t y, size_t width, size_t height)
@safe
{
    if (width == 0 || height == 0 || x > info.width || y > info.height
        || width > info.width - x || height > info.height - y)
        return TiffPlanResult(TiffDecodeError.invalidRegion);
    TiffRegionPlan plan = TiffRegionPlan(info, levelIndex, x, y, width, height);
    if (!info.unsignedSamples)
        return TiffPlanResult(TiffDecodeError.unsupportedLayout);
    auto bits = info.bitsPerSample == 0 ? 0 : info.bitsPerSample;
    if (bits != 0 && bits % 8 == 0)
    {
        auto bytesPerSample = bits / 8;
        plan.decodedBytes = cast(ulong) width * height
            * info.samplesPerPixel * bytesPerSample;
    }
    if (info.tileOffsets.count != 0)
    {
        if (info.tileWidth == 0 || info.tileLength == 0)
            return TiffPlanResult(TiffDecodeError.unsupportedLayout);
        auto across = (info.width + info.tileWidth - 1) / info.tileWidth;
        auto firstX = x / info.tileWidth;
        auto lastX = (x + width - 1) / info.tileWidth;
        auto firstY = y / info.tileLength;
        auto lastY = (y + height - 1) / info.tileLength;
        plan.blockCount = (lastX - firstX + 1) * (lastY - firstY + 1);
        auto counts = readLongValues(source, info.tileByteCounts, info.header.littleEndian, info.header.bigTiff);
        foreach (tileY; firstY .. lastY + 1)
            foreach (tileX; firstX .. lastX + 1)
            {
                auto index = tileY * across + tileX;
                if (index >= counts.length)
                    return TiffPlanResult(TiffDecodeError.truncated);
                plan.encodedBytes += counts[index];
            }
    }
    else if (info.stripOffsets.count != 0)
    {
        if (info.rowsPerStrip == 0)
            return TiffPlanResult(TiffDecodeError.unsupportedLayout);
        auto first = y / info.rowsPerStrip;
        auto last = (y + height - 1) / info.rowsPerStrip;
        plan.blockCount = last - first + 1;
        auto counts = readLongValues(source, info.stripByteCounts, info.header.littleEndian, info.header.bigTiff);
        if (last >= counts.length)
            return TiffPlanResult(TiffDecodeError.truncated);
        foreach (index; first .. last + 1)
            plan.encodedBytes += counts[index];
    }
    else
        return TiffPlanResult(TiffDecodeError.unsupportedLayout);
    return TiffPlanResult(TiffDecodeError.none, plan);
}

/** Inspect the classic-TIFF IFD chain as potential resolution levels. */
TiffLevelsResult inspectLevels(ByteSource source)
@safe
{
    auto header = inspectHeader(source);
    if (!header.ok)
        return TiffLevelsResult(TiffDecodeError.sourceFailure);
    TiffLevelInfo[] parsed;
    auto parsedOffset = header.header.firstIfdOffset;
    while (parsedOffset != 0)
    {
        auto level = inspectIfd(source, header.header, parsedOffset);
        if (!level.ok)
            return TiffLevelsResult(TiffDecodeError.sourceFailure);
        parsed ~= TiffLevelInfo(parsedOffset, level.info.width,
            level.info.height, level.info.nextIfdOffset);
        parsedOffset = level.info.nextIfdOffset;
    }
    return TiffLevelsResult(TiffDecodeError.none, parsed);
}

/**
 * Select the coarsest available level that still covers the requested output
 * dimensions. Ties prefer the first level in the IFD chain.
 */
TiffSelectionResult selectLevel(scope const(TiffLevelInfo)[] levels,
    size_t requestedWidth, size_t requestedHeight)
@safe pure nothrow @nogc
{
    if (levels.length == 0 || requestedWidth == 0 || requestedHeight == 0)
        return TiffSelectionResult(TiffDecodeError.invalidRegion);
    size_t selected = size_t.max;
    ulong selectedArea = ulong.max;
    foreach (i, level; levels)
    {
        if (level.width < requestedWidth || level.height < requestedHeight)
            continue;
        auto area = cast(ulong) level.width * level.height;
        if (area < selectedArea)
        {
            selected = i;
            selectedArea = area;
        }
    }
    if (selected == size_t.max)
        return TiffSelectionResult(TiffDecodeError.invalidRegion);
    return TiffSelectionResult(TiffDecodeError.none,
        TiffLevelSelection(selected, levels[selected]));
}

unittest
{
    const TiffLevelInfo[] levels =
    [
        TiffLevelInfo(8, 4096, 4096, 0),
        TiffLevelInfo(128, 1024, 1024, 0),
        TiffLevelInfo(256, 256, 256, 0)
    ];
    auto selected = selectLevel(levels, 800, 600);
    assert(selected.ok);
    assert(selected.selection.levelIndex == 1);
    assert(!selectLevel(levels, 8192, 8192).ok);
}

private TiffDecodeResult decodeTiled(ByteSource source, TiffImageInfo info,
    size_t x, size_t y, size_t width, size_t height, size_t bytesPerPixel,
    scope TiffScratch* scratch)
@safe
{
    if (info.tileWidth == 0 || info.tileLength == 0
        || info.tileByteCounts.count != info.tileOffsets.count)
        return TiffDecodeResult(TiffDecodeError.unsupportedLayout);
    auto offsets = readLongValues(source, info.tileOffsets, info.header.littleEndian, info.header.bigTiff, scratch);
    auto counts = readLongValues(source, info.tileByteCounts, info.header.littleEndian, info.header.bigTiff, scratch);
    if (offsets.length == 0 || counts.length != offsets.length)
        return TiffDecodeResult(TiffDecodeError.sourceFailure);
    if (info.tileWidth > size_t.max / bytesPerPixel)
        return TiffDecodeResult(TiffDecodeError.invalidRegion);
    auto samplesPerPixel = cast(size_t) info.samplesPerPixel;
    auto bytesPerSample = info.bitsPerSample / 8;
    auto tileRowBytes = cast(size_t) info.tileWidth * bytesPerPixel;
    if (info.tileLength > size_t.max / tileRowBytes)
        return TiffDecodeResult(TiffDecodeError.invalidRegion);
    auto tileBytes = tileRowBytes * cast(size_t) info.tileLength;
    auto output = new ubyte[](width * height * bytesPerPixel);
    auto jpegTables = readTagBytes(source, info.jpegTables,
        info.header.littleEndian, info.header.bigTiff, 1, scratch);
    if (info.jpegTables.count != 0 && jpegTables.length == 0)
        return TiffDecodeResult(TiffDecodeError.sourceFailure);
    const tilesAcross = (cast(size_t)info.width - 1) / info.tileWidth + 1;
    auto firstTileX = x / info.tileWidth;
    auto lastTileX = (x + width - 1) / info.tileWidth;
    auto firstTileY = y / info.tileLength;
    auto lastTileY = (y + height - 1) / info.tileLength;
    foreach (tileY; firstTileY .. lastTileY + 1)
        foreach (tileX; firstTileX .. lastTileX + 1)
        {
            if (tileY > (size_t.max - tileX) / tilesAcross)
                return TiffDecodeResult(TiffDecodeError.truncated);
            const tileIndex = tileY * tilesAcross + tileX;
            if (tileIndex >= offsets.length)
                return TiffDecodeResult(TiffDecodeError.truncated);
            if (info.compression == 1 && counts[tileIndex] < tileBytes)
                return TiffDecodeResult(TiffDecodeError.truncated);
            const encodedCount = info.compression == 1 ? tileBytes : counts[tileIndex];
            if (encodedCount == 0 || encodedCount > size_t.max
                || !reserve(scratch, cast(size_t)encodedCount) || !reserve(scratch, tileBytes))
                return TiffDecodeResult(TiffDecodeError.truncated);
            const encodedBytes = cast(size_t)encodedCount;
            auto encoded = new ubyte[](encodedBytes);
            auto read = source.read(ByteRange(offsets[tileIndex], encodedBytes),
                encoded[], ReadLimits(encodedBytes));
            if (!read.hasValue || read.value.bytesRead != encodedBytes)
                return TiffDecodeResult(TiffDecodeError.sourceFailure);
            auto tile = new ubyte[](tileBytes);
            if (!decodePayload(info.compression, encoded[], tile[],
                info.tileWidth, info.tileLength, samplesPerPixel, jpegTables[], scratch))
                return TiffDecodeResult(TiffDecodeError.truncated);
            if (scratch !is null)
            {
                ++scratch.blocksDecoded;
                scratch.blockBytesDecoded += tileBytes;
            }
            if (info.predictor == 2)
                applyPredictor(tile, info.tileWidth, info.tileLength, bytesPerPixel,
                    info.bitsPerSample / 8, info.header.littleEndian);
            else if (info.predictor != 0 && info.predictor != 1)
                return TiffDecodeResult(TiffDecodeError.unsupportedLayout);
            auto tileLeft = tileX * info.tileWidth;
            auto tileTop = tileY * info.tileLength;
            auto copyLeft = x > tileLeft ? x : tileLeft;
            auto copyTop = y > tileTop ? y : tileTop;
            auto copyRight = (x + width) < (tileLeft + info.tileWidth)
                ? x + width : tileLeft + info.tileWidth;
            auto copyBottom = (y + height) < (tileTop + info.tileLength)
                ? y + height : tileTop + info.tileLength;
            foreach (row; copyTop .. copyBottom)
            {
                auto sourceStart = (row - tileTop) * tileRowBytes
                    + (copyLeft - tileLeft) * bytesPerPixel;
                auto destinationStart = (row - y) * width * bytesPerPixel
                    + (copyLeft - x) * bytesPerPixel;
                auto count = (copyRight - copyLeft) * bytesPerPixel;
                output[destinationStart .. destinationStart + count] =
                    tile[sourceStart .. sourceStart + count];
            }
        }
    auto format = info.bitsPerSample == 8 ? SampleFormat.u8 : SampleFormat.u16;
    auto description = ImageRegionInfo(width, height, info.samplesPerPixel,
        format, PixelLayout.interleaved, width * bytesPerPixel,
        bytesPerPixel, 0);
    description.representation = info.representation;
    return TiffDecodeResult(TiffDecodeError.none,
        ImageRegion(description, x, y, output, null, PixelStorage.owned));
}

private double bitsAsDouble(ulong bits) @trusted pure nothrow @nogc
{
    return *cast(double*)&bits;
}

private double[] readDoubleValues(ByteSource source, TiffTagReference reference,
    bool little, bool bigTiff, scope TiffScratch* scratch) @safe
{
    if (reference.count == 0 || reference.type != 12)
        return null;
    const bytes = readTagBytes(source, reference, little, bigTiff, 8, scratch);
    if (bytes.length == 0 || !reserve(scratch, bytes.length))
        return null;
    auto values = new double[](bytes.length / 8);
    foreach (i; 0 .. values.length)
        values[i] = bitsAsDouble(read64(bytes[i * 8 .. i * 8 + 8], little));
    return values;
}

private bool populateGeoTechnical(ByteSource source, ref TiffImageInfo info,
    scope TiffScratch* scratch)
@safe
{
    if (info.geoKeyDirectoryCount != 0)
    {
        if (info.geoKeyDirectoryRef.type != 3)
            return false;
        const bytes = readTagBytes(source, info.geoKeyDirectoryRef,
            info.header.littleEndian, info.header.bigTiff, 2, scratch);
        if (bytes.length == 0)
            return false;
        if (!reserve(scratch, bytes.length))
            return false;
        info.geoKeyDirectoryValues = new ushort[](cast(size_t) info.geoKeyDirectoryCount);
        foreach (i; 0 .. info.geoKeyDirectoryValues.length)
            info.geoKeyDirectoryValues[i] = read16(bytes[i * 2 .. i * 2 + 2],
                info.header.littleEndian);
        if (info.geoKeyDirectoryValues.length < 4
            || info.geoKeyDirectoryValues[0] != 1
            || info.geoKeyDirectoryValues.length
                < 4 + info.geoKeyDirectoryValues[3] * 4)
            return false;
        info.hasModelTypeGeoKey = info.geoKeyShort(1024,
            info.modelTypeGeoKey);
        info.hasRasterTypeGeoKey = info.geoKeyShort(1025,
            info.rasterTypeGeoKey);
        info.hasGeographicCrsGeoKey = info.geoKeyShort(2048,
            info.geographicCrsGeoKey);
        info.hasProjectedCrsGeoKey = info.geoKeyShort(3072,
            info.projectedCrsGeoKey);
    }
    if (info.noDataCount != 0)
    {
        info.noDataValue = readTagBytes(source, info.noData,
            info.header.littleEndian, info.header.bigTiff, 1, scratch);
        if (info.noDataValue.length != info.noDataCount)
            return false;
    }
    if (info.modelPixelScaleCount != 0)
    {
        info.modelPixelScale = readDoubleValues(source,
            info.modelPixelScaleValues, info.header.littleEndian, info.header.bigTiff, scratch);
        if (info.modelPixelScale.length != info.modelPixelScaleCount)
            return false;
    }
    if (info.modelTiepointCount != 0)
    {
        info.modelTiepoint = readDoubleValues(source,
            info.modelTiepointValues, info.header.littleEndian, info.header.bigTiff, scratch);
        if (info.modelTiepoint.length != info.modelTiepointCount)
            return false;
    }
    if (info.modelTransformationCount != 0)
    {
        info.modelTransformation = readDoubleValues(source,
            info.modelTransformationValues, info.header.littleEndian, info.header.bigTiff, scratch);
        if (info.modelTransformation.length != info.modelTransformationCount)
            return false;
    }
    return true;
}

// Resolve only the already supported 1..4-component uniform SHORT depths.
// Mixed/malformed component counts remain unknown and fail the decoder's layout
// gate. Loading these facts during inspection also fixes plan.decodedBytes and
// decoded.sourceInfo, rather than patching the pixel decoder alone.
private bool populateComponentBits(ByteSource source, ref TiffImageInfo info,
    scope TiffScratch* scratch) @safe
{
    const reference=info.bitsPerSampleValues;
    if(reference.count<=1 || reference.count>4 || reference.count!=info.samplesPerPixel || reference.type!=3)
        return true;
    const values=readLongValues(source,reference,info.header.littleEndian,info.header.bigTiff,scratch);
    if(values.length!=reference.count)return false;
    foreach(value;values)if(value!=values[0])return true;
    info.bitsPerSample=cast(uint)values[0];
    return true;
}

package immutable ImageRepresentation jpegPlaneRepresentation = ImageRepresentation(
    SampleRepresentation(SampleNumericType.unsignedInteger, 8, SamplePacking.byteAligned,
        ByteOrder.notApplicable, MetadataState.known), MetadataState.absent,
    MetadataState.absent, AlphaInfo(MetadataState.absent));

// Preserve technical source facts without expanding the unsigned decode gate.
private bool populateRepresentation(ByteSource source, ref TiffImageInfo info,
    scope TiffScratch* scratch) @safe
{
    auto samples = SampleRepresentation(SampleNumericType.unsignedInteger,
        info.bitsPerSample, SamplePacking.unknown, ByteOrder.unknown, MetadataState.known);
    if (info.bitsPerSample != 0 && info.bitsPerSample % 8 == 0)
    {
        samples.packing = SamplePacking.byteAligned;
        samples.byteOrder = info.bitsPerSample == 8 ? ByteOrder.notApplicable
            : info.header.littleEndian ? ByteOrder.littleEndian : ByteOrder.bigEndian;
    }

    if (info.sampleFormatTags != 0)
    {
        samples.numericType = SampleNumericType.unknown;
        samples.numericState = MetadataState.unsupported;
        const reference = info.sampleFormatValues;
        if (info.sampleFormatTags > 1)
            samples.numericState = MetadataState.conflicting;
        else if (reference.type == 3 && reference.count > 0 && reference.count <= 4
            && reference.count == info.samplesPerPixel)
        {
            const values = readLongValues(source, reference, info.header.littleEndian,
                info.header.bigTiff, scratch);
            if (values.length != reference.count)
                return false;
            ulong kind = values[0];
            foreach (value; values)
                if (value != kind)
                    samples.numericState = MetadataState.conflicting;
            if (samples.numericState != MetadataState.conflicting && kind >= 1 && kind <= 3)
            {
                samples.numericType = kind == 1 ? SampleNumericType.unsignedInteger
                    : kind == 2 ? SampleNumericType.signedInteger
                    : SampleNumericType.floatingPoint;
                samples.numericState = MetadataState.known;
            }
        }
    }
    info.unsignedSamples = samples.numericType == SampleNumericType.unsignedInteger
        && samples.numericState == MetadataState.known;
    auto palette = info.paletteTag || info.photometric == 3
        ? MetadataState.unsupported : MetadataState.absent;
    auto cfa = info.cfaTag || info.photometric == 32803
        ? MetadataState.unsupported : MetadataState.absent;
    info.representation = ImageRepresentation(samples, palette, cfa,
        inspectTiffAlpha(source, info, scratch));
    return true;
}

private AlphaInfo inspectTiffAlpha(ByteSource source, ref const TiffImageInfo info,
    scope TiffScratch* scratch) @safe
{
    if (info.extraSampleTags == 0)
        return AlphaInfo(MetadataState.absent);
    if (info.extraSampleTags > 1)
        return AlphaInfo(MetadataState.conflicting);

    const reference = info.extraSamples;
    const base = info.photometric == 2 || info.photometric == 6 || info.photometric == 8
        ? 3 : 1;
    if (reference.type != 3 || reference.count == 0 || reference.count > 4
        || reference.count + base > info.samplesPerPixel)
        return AlphaInfo(MetadataState.unsupported);
    const values = readLongValues(source, reference, info.header.littleEndian,
        info.header.bigTiff, scratch);
    if (values.length != reference.count)
        return AlphaInfo(MetadataState.unknown);

    auto alpha = AlphaInfo(MetadataState.unknown);
    foreach (i, value; values)
    {
        if (value > 2)
            return AlphaInfo(MetadataState.unsupported);
        if (value == 0)
            continue;
        if (alpha.state == MetadataState.known)
            return AlphaInfo(MetadataState.conflicting);
        alpha = AlphaInfo(MetadataState.known,
            value == 1 ? AlphaSignal.associated : AlphaSignal.unassociated,
            info.samplesPerPixel - values.length + i);
    }
    return alpha;
}

private ulong[] readLongValues(ByteSource source, TiffTagReference reference, bool little,
    bool bigTiff = false, scope TiffScratch* scratch = null)
@safe
{
    if (reference.count == 0)
        return null;
    if (reference.type != 3 && reference.type != 4 && reference.type != 16
        && reference.type != 17 && reference.type != 18)
        return null;
    auto elementBytes = reference.type == 3 ? 2 :
        (reference.type == 16 || reference.type == 17 || reference.type == 18) ? 8 : 4;
    const inlineBytes=bigTiff?8:4;
    if (reference.count > size_t.max / ulong.sizeof
        || !reserve(scratch, cast(size_t)reference.count * ulong.sizeof))
        return null;
    if (reference.count <= inlineBytes/elementBytes)
    {
        auto values = new ulong[](reference.count);
        const mask=elementBytes==8?ulong.max:(1UL<<(elementBytes*8))-1;
        foreach (i; 0 .. reference.count)
        {
            const shift=(little?i*elementBytes:inlineBytes-(i+1)*elementBytes)*8;
            values[i]=(reference.valueOffset>>shift)&mask;
        }
        return values;
    }
    auto length = cast(size_t) reference.count * elementBytes;
    if (!reserve(scratch, length))
        return null;
    ubyte[] bytes = new ubyte[](length);
    auto result = source.read(ByteRange(reference.valueOffset, length), bytes[],
        ReadLimits(length));
    if (!result.hasValue || result.value.bytesRead != length)
        return null;
    auto values = new ulong[](reference.count);
    foreach (i; 0 .. reference.count)
        values[i] = reference.type == 3
            ? read16(bytes[i * 2 .. i * 2 + 2], little)
            : reference.type == 4
                ? read32(bytes[i * 4 .. i * 4 + 4], little)
                : read64(bytes[i * 8 .. i * 8 + 8], little);
    return values;
}

private ubyte[] readTagBytes(ByteSource source, TiffTagReference reference,
    bool little, bool bigTiff, size_t elementBytes = 1, scope TiffScratch* scratch = null)
@safe
{
    if (reference.count == 0 || reference.count > size_t.max / elementBytes)
        return null;
    const length = cast(size_t) reference.count * elementBytes;
    if (!reserve(scratch, length))
        return null;
    ubyte[] bytes = new ubyte[](length);
    const inlineBytes = bigTiff ? 8 : 4;
    if (length <= inlineBytes)
    {
        foreach (i; 0 .. length)
            bytes[i] = cast(ubyte)(reference.valueOffset >>
                (little ? i * 8 : (inlineBytes - 1 - i) * 8));
        return bytes;
    }
    auto result = source.read(ByteRange(reference.valueOffset, length), bytes[],
        ReadLimits(length));
    return result.hasValue && result.value.bytesRead == bytes.length ? bytes : null;
}

private void applyPredictor(scope ubyte[] bytes, size_t width, size_t rows,
    size_t bytesPerPixel, size_t sampleBytes = 1, bool little = true)
@safe pure nothrow @nogc
{
    if (bytesPerPixel == 0 || width == 0)
        return;
    auto rowBytes = width * bytesPerPixel;
    foreach (row; 0 .. rows)
    {
        auto start = row * rowBytes;
        foreach (pixel; 1 .. width)
        {
            auto current = start + pixel * bytesPerPixel;
            auto previous = current - bytesPerPixel;
            if (sampleBytes == 1)
                foreach (b; 0 .. bytesPerPixel)
                    bytes[current + b] += bytes[previous + b];
            else
                foreach (component; 0 .. bytesPerPixel / 2)
                {
                    const c = current + component * 2;
                    const p = previous + component * 2;
                    const value = cast(ushort)(read16(bytes[c .. c + 2], little)
                        + read16(bytes[p .. p + 2], little));
                    bytes[c] = cast(ubyte)(little ? value : value >> 8);
                    bytes[c + 1] = cast(ubyte)(little ? value >> 8 : value);
                }
        }
    }
}

private TiffInspectionResult validateHeader(bool little, ushort tiffVersion,
    ulong offset, bool bigTiff)
@safe pure nothrow @nogc
{
    if (tiffVersion != 42 && tiffVersion != 43)
        return TiffInspectionResult(TiffInspectionError.invalidMagic);
    if (offset < 8)
        return TiffInspectionResult(TiffInspectionError.invalidRange);
    auto header = TiffHeader(little, tiffVersion, offset, bigTiff);
    return TiffInspectionResult(TiffInspectionError.none, header, TiffImageInfo.init);
}

private ushort read16(const(ubyte)[] bytes, bool little)
@safe pure nothrow @nogc
{
    return little ? cast(ushort)(bytes[0] | (bytes[1] << 8))
        : cast(ushort)((bytes[0] << 8) | bytes[1]);
}

private uint read32(const(ubyte)[] bytes, bool little)
@safe pure nothrow @nogc
{
    return little ? cast(uint)(bytes[0] | (bytes[1] << 8)
        | (bytes[2] << 16) | (bytes[3] << 24))
        : cast(uint)((bytes[0] << 24) | (bytes[1] << 16)
            | (bytes[2] << 8) | bytes[3]);
}

private ulong read64(const(ubyte)[] bytes, bool little)
@safe pure nothrow @nogc
{
    ulong value;
    if (little)
        foreach_reverse (i; 0 .. 8) value = (value << 8) | bytes[i];
    else
        foreach (i; 0 .. 8) value = (value << 8) | bytes[i];
    return value;
}

private uint scalarValue(ushort type, uint count, uint value, bool little)
@safe pure nothrow @nogc
{
    if (count != 1)
        return 0;
    if (type == 3)
        return little ? value & 0xffff : value >> 16;
    if (type == 4)
        return value;
    return 0;
}

private ulong scalarValue64(ushort type, ulong count, ulong value, bool little)
@safe pure nothrow @nogc
{
    if (count != 1)
        return 0;
    if (type == 3)
        return little ? value & 0xffff : value >> 48;
    if (type == 4)
        return little ? value & 0xffff_ffffUL : value >> 32;
    if (type == 16 || type == 17 || type == 18)
        return value;
    return 0;
}

private TiffInspectionError mapError(ReadError error)
@safe pure nothrow @nogc
{
    final switch (error)
    {
        case ReadError.none: return TiffInspectionError.none;
        case ReadError.invalidRange: return TiffInspectionError.invalidRange;
        case ReadError.endOfSource:
        case ReadError.destinationTooSmall:
        case ReadError.limitExceeded: return TiffInspectionError.truncated;
        case ReadError.rangeUnavailable:
        case ReadError.sourceFailure: return TiffInspectionError.sourceFailure;
    }
}

unittest
{
    import transport : MemorySource;

    ubyte[] little = [ubyte('I'), ubyte('I'), 42, 0, 8, 0, 0, 0];
    auto littleResult = inspectHeader(new MemorySource(little));
    assert(littleResult.ok);
    assert(littleResult.header.littleEndian);
    assert(littleResult.header.firstIfdOffset == 8);

    ubyte[] big = [ubyte('M'), ubyte('M'), 0, 42, 0, 0, 0, 8];
    auto bigResult = inspectHeader(new MemorySource(big));
    assert(bigResult.ok);
    assert(!bigResult.header.littleEndian);

    ubyte[] truncated = [ubyte('I'), ubyte('I')];
    auto truncatedResult = inspectHeader(new MemorySource(truncated));
    assert(truncatedResult.error == TiffInspectionError.truncated);
}

unittest
{
    // Two rows of four UInt8 samples encoded with horizontal differencing.
    ubyte[] encoded = [1, 1, 1, 1, 4, 1, 1, 1];
    applyPredictor(encoded, 4, 2, 1);
    assert(encoded == [1, 2, 3, 4, 4, 5, 6, 7]);

    // Two interleaved UInt8 components each add to their own predecessor.
    ubyte[] interleaved = [1, 0, 1, 0];
    applyPredictor(interleaved, 2, 1, 2);
    assert(interleaved == [1, 0, 2, 0]);

    foreach (little; [true, false])
    {
        // Full-word carry, wrap and independent interleaved components.
        ubyte[] words = little
            ? [ubyte(255),0, 255,255, 1,0, 2,0]
            : [ubyte(0),255, 255,255, 0,1, 0,2];
        applyPredictor(words, 2, 1, 4, 2, little);
        assert(read16(words[4..6],little) == 256);
        assert(read16(words[6..8],little) == 1);
    }
}

unittest
{
    // Minimal little-endian 2x2 UInt8 TIFF with one uncompressed strip.
    ubyte[] file = new ubyte[](126);
    file[0 .. 2] = [ubyte('I'), ubyte('I')];
    file[2] = 42;
    file[4] = 8;
    file[8] = 9;
    void put16(size_t p, ushort value)
    {
        file[p] = cast(ubyte) value;
        file[p + 1] = cast(ubyte) (value >> 8);
    }
    void put32(size_t p, uint value)
    {
        file[p] = cast(ubyte) value;
        file[p + 1] = cast(ubyte) (value >> 8);
        file[p + 2] = cast(ubyte) (value >> 16);
        file[p + 3] = cast(ubyte) (value >> 24);
    }
    void entry(size_t index, ushort tag, ushort type, uint count, uint value)
    {
        auto p = 10 + index * 12;
        put16(p, tag);
        put16(p + 2, type);
        put32(p + 4, count);
        put32(p + 8, value);
    }
    entry(0, 256, 3, 1, 2);
    entry(1, 257, 3, 1, 2);
    entry(2, 258, 3, 1, 8);
    entry(3, 259, 3, 1, 1);
    entry(4, 262, 3, 1, 1);
    entry(5, 273, 4, 1, 122);
    entry(6, 277, 3, 1, 1);
    entry(7, 278, 4, 1, 2);
    entry(8, 279, 4, 1, 4);
    file[122 .. 126] = [1, 2, 3, 4];

    import transport : MemorySource;
    auto source = new MemorySource(file);
    auto info = inspect(source);
    assert(info.ok);
    assert(info.info.width == 2 && info.info.height == 2);
    auto decoded = decodeRegion(source, 1, 0, 1, 2);
    assert(decoded.ok);
    assert(decoded.region.info.componentCount == 1);
    assert(decoded.region.data == [2, 4]);
    assert(decoded.sourceInfo.width == 2 && decoded.sourceInfo.height == 2);
    assert(decoded.sourceInfo.compression == 1);
}

version(unittest) private ubyte[] bitsArrayFixture(bool little,scope const(ushort)[] bits,uint components,bool big=false)
@safe
{
    const sampleBytes=bits[0]==16?2:1;
    const dataStart=big?512:160;
    auto file=new ubyte[dataStart+4*components*sampleBytes];
    void put16(size_t p,ushort value) @safe
    {file[p]=cast(ubyte)(little?value:value>>8);file[p+1]=cast(ubyte)(little?value>>8:value);}
    void put32(size_t p,uint value) @safe
    {foreach(i;0..4)file[p+i]=cast(ubyte)(value>>(little?8*i:8*(3-i)));}
    void put64(size_t p,ulong value) @safe
    {foreach(i;0..8)file[p+i]=cast(ubyte)(value>>(little?8*i:8*(7-i)));}
    void entry(size_t i,ushort tag,ushort type,uint count,uint value) @safe
    {
        const p=(big?24:10)+(big?20:12)*i;put16(p,tag);put16(p+2,type);
        if(big)put64(p+4,count);else put32(p+4,count);
        const v=p+(big?12:8);
        if(tag==258 && count>1 && count*2<=(big?8:4))
            foreach(j,b;bits)put16(v+2*j,b);
        else if(type==3 && count==1)put16(v,cast(ushort)value);
        else if(type==4 && count==1)put32(v,value);
        else if(big)put64(v,value);else put32(v,value);
    }
    file[0]=file[1]=cast(ubyte)(little?'I':'M');
    if(big){put16(2,43);put16(4,8);put64(8,16);put64(16,9);}
    else{put16(2,42);put32(4,8);put16(8,9);}
    entry(0,256,3,1,2);entry(1,257,3,1,2);
    entry(2,258,3,cast(uint)bits.length,bits.length==1?bits[0]:128);
    if(!big && bits.length>2)foreach(i,value;bits)put16(128+2*i,value);
    entry(3,259,3,1,1);entry(4,262,3,1,components==3?2:1);
    entry(5,273,4,1,dataStart);entry(6,277,3,1,cast(uint)components);
    entry(7,278,4,1,2);entry(8,279,4,1,cast(uint)(file.length-dataStart));
    foreach(i;dataStart..file.length)file[i]=cast(ubyte)(i-dataStart+1);
    return file;
}

@safe unittest
{
    import transport : MemorySource;
    foreach(big;[false,true])foreach(little;[true,false])foreach(depth;[ushort(8),ushort(16)])foreach(components;[2,3,4])
    {
        auto bits=new ushort[components];bits[]=depth;
        auto file=bitsArrayFixture(little,bits,components,big);
        auto source=new MemorySource(file);
        auto metadata=inspect(source);
        assert(metadata.ok && metadata.info.bitsPerSample==depth,"uniform component bit depth must resolve");
        auto plan=planRegion(source,1,0,1,2);
        assert(plan.ok && plan.plan.decodedBytes==2*components*(depth/8));
        auto decoded=decodeRegion(source,1,0,1,2);
        assert(decoded.ok && decoded.sourceInfo.bitsPerSample==depth);
        assert(decoded.region.info.sampleFormat==(depth==8?SampleFormat.u8:SampleFormat.u16));
        const representation = decoded.region.info.representation;
        assert(decoded.region.storage == PixelStorage.owned);
        assert(representation.samples.numericType == SampleNumericType.unsignedInteger);
        assert(representation.samples.bitDepth == depth);
        assert(representation.samples.packing == SamplePacking.byteAligned);
        assert(representation.samples.byteOrder == (depth == 8 ? ByteOrder.notApplicable
            : little ? ByteOrder.littleEndian : ByteOrder.bigEndian));
        const pixelBytes=components*(depth/8);
        assert(decoded.region.info.sampleStrideBytes==pixelBytes);
        assert(decoded.region.info.rowStrideBytes==pixelBytes && decoded.region.info.planeStrideBytes==0);
        const start=big?512:160;
        assert(decoded.region.data[0..pixelBytes]==file[start+pixelBytes..start+2*pixelBytes]);
        assert(decoded.region.data[pixelBytes..$]==file[start+3*pixelBytes..start+4*pixelBytes]);
    }
    auto mixed=bitsArrayFixture(true,[ushort(8),16,8],3);
    assert(decodeRegion(new MemorySource(mixed),0,0,2,2).error==TiffDecodeError.unsupportedLayout);
    auto wrongCount=bitsArrayFixture(true,[ushort(8),8],3);
    assert(decodeRegion(new MemorySource(wrongCount),0,0,2,2).error==TiffDecodeError.unsupportedLayout);
    auto truncated=bitsArrayFixture(true,[ushort(8),8,8],3);
    assert(!inspect(new MemorySource(truncated[0..130])).ok);
}

unittest
{
    // GeoKeyDirectoryTag uses a four-SHORT header followed by four-SHORT
    // entries: key id, location, count and value/offset.
    TiffImageInfo info;
    info.geoKeyDirectoryValues = [
        cast(ushort)1, 1, 0, 1,
        cast(ushort)1024, 0, 1, 1
    ];
    ushort value;
    assert(info.geoKeyShort(1024, value) && value == 1);
    assert(!info.geoKeyShort(1025, value));

    auto malformed = info;
    malformed.geoKeyDirectoryValues[3] = 2;
    assert(!malformed.geoKeyShort(1024, value));

    auto external = info;
    external.geoKeyDirectoryValues[5] = 34736;
    assert(!external.geoKeyShort(1024, value));
}

unittest
{
    import transport : MemorySource;

    ubyte[] tiffHeader = ['M', 'M', 0, 42, 0, 0, 0, 8];
    auto detected = detectFormat(new MemorySource(tiffHeader));
    assert(detected.ok);
    assert(detected.format == ImageFormat.tiff);

    ubyte[] unknown = ['N', 'O', 'P', 'E', 0, 0, 0, 0];
    auto rejected = detectFormat(new MemorySource(unknown));
    assert(rejected.ok);
    assert(rejected.format == ImageFormat.unknown);
}

unittest
{
    // Decoder-level metadata receipt for odd dimensions and both subsampling
    // layouts. The padded source stride also proves that the fixture is not
    // relying on tightly packed RGB rows.
    import imageio.region : ComponentRole, SourceModel;

    const width = 5, height = 3, stride = width * 3 + 2;
    auto rgb = new ubyte[](stride * height);
    foreach (y; 0 .. height)
        foreach (x; 0 .. width)
        {
            auto p = y * stride + x * 3;
            rgb[p .. p + 3] = [cast(ubyte)(x * 20), cast(ubyte)(y * 30), 90];
        }

    foreach (sampling; [Sampling.s420, Sampling.s422])
    {
        auto encoded = new ubyte[](64 * 1024);
        auto written = encodeJpeg(Info(cast(uint)width, cast(uint)height, 3),
            rgb, stride, encoded, EncodeOptions(75, sampling, 1));
        assert(written.ok);

        auto decoded = decodeJpegPlanes(encoded[0 .. written.written]);
        assert(decoded.ok);
        assert(decoded.region.info.sourceModel == SourceModel.yCbCr);
        assert(decoded.region.info.colorMetadata.state == MetadataState.known);
        assert(decoded.region.info.colorMetadata.modelState == MetadataState.known);
        assert(decoded.region.info.colorMetadata.bitDepth == 8);
        assert(decoded.region.info.colorMetadata.bitDepthState == MetadataState.known);
        assert(decoded.region.info.colorMetadata.rangeState == MetadataState.absent);
        assert(decoded.region.info.colorMetadata.transferState == MetadataState.absent);
        assert(decoded.region.info.colorMetadata.primariesState == MetadataState.absent);
        assert(decoded.region.planes.length == 3);
        assert(decoded.region.planes[0].info.role == ComponentRole.luma);
        assert(decoded.region.planes[1].info.role == ComponentRole.chromaBlue);
        assert(decoded.region.planes[2].info.role == ComponentRole.chromaRed);

        const expectedHeight = sampling == Sampling.s420 ? 2 : 3;
        assert(decoded.region.planes[1].info.horizontalSampling == 1);
        assert(decoded.region.planes[1].info.verticalSampling == 1);
        assert(decoded.region.planes[1].width == (width + 1) / 2);
        assert(decoded.region.planes[1].height == expectedHeight);
        assert(!decoded.region.planes[1].info.geometry.valid);
        assert(decoded.region.planes[1].info.geometry.horizontalFactor == 2);
        assert(decoded.region.planes[1].info.geometry.verticalFactor
            == (sampling == Sampling.s420 ? 2 : 1));
        assert(decoded.region.planes[1].originX == 0
            && decoded.region.planes[1].originY == 0);

        foreach (oy; 0 .. 2)
            foreach (ox; 0 .. 2)
            {
                auto roi = decodeJpegRegion(encoded[0 .. written.written], ox, oy,
                    3, 2);
                assert(roi.ok);
                assert(roi.region.originX == ox && roi.region.originY == oy);
                assert(roi.region.info.width == 3 && roi.region.info.height == 2);
                assert(roi.region.planes[0].originX == ox
                    && roi.region.planes[0].originY == oy);
                auto chroma = roi.region.planes[1];
                assert(chroma.info.role == ComponentRole.chromaBlue);
                assert(chroma.referenceOffsetX.numerator == ox % 2
                    && chroma.referenceOffsetX.denominator == 2);
                assert(chroma.referenceOffsetY.numerator
                    == (sampling == Sampling.s420 ? oy % 2 : 0));
                assert(chroma.referenceOffsetY.denominator
                    == (sampling == Sampling.s420 ? 2 : 1));
                auto sx = sampleCenter(chroma.originX, 0,
                    chroma.info.geometry.horizontalFactor,
                    chroma.referenceOffsetX);
                auto sy = sampleCenter(chroma.originY, 0,
                    chroma.info.geometry.verticalFactor,
                    chroma.referenceOffsetY);
                assert(sx.valid && sy.valid);
            }

        // Boundary-ending and one-pixel windows must retain the same public
        // origin/phase contract; these are the cases most likely to expose
        // accidental floor-division or zero-sized plane handling.
        foreach (xy; [[size_t(0), size_t(0)], [size_t(4), size_t(0)],
            [size_t(0), size_t(2)], [size_t(4), size_t(2)]])
        {
            auto edge = decodeJpegRegion(encoded[0 .. written.written],
                xy[0], xy[1], 1, 1);
            assert(edge.ok);
            assert(edge.region.info.width == 1 && edge.region.info.height == 1);
            assert(edge.region.originX == xy[0] && edge.region.originY == xy[1]);
            auto edgeChroma = edge.region.planes[1];
            assert(edgeChroma.width >= 1 && edgeChroma.height >= 1);
            assert(edgeChroma.referenceOffsetX.numerator == xy[0] % 2);
            assert(edgeChroma.referenceOffsetY.numerator
                == (sampling == Sampling.s420 ? xy[1] % 2 : 0));
        }

        auto invalid = decodeJpegRegion(encoded[0 .. written.written],
            width, 0, 1, 1);
        assert(!invalid.ok && invalid.error == TiffDecodeError.invalidRegion);
    }
}

@safe unittest
{
    import imageio.tiff_write : TiffWriteInfo, writeClassicTiff;
    import transport : MemorySink, MemorySource;

    auto file = bitsArrayFixture(true, [ushort(16)], 1);
    // Replace the optional Compression field with an explicit SampleFormat.
    const entry = 10 + 3 * 12;
    file[entry .. entry + 12] = [0x53, 1, 3, 0, 1, 0, 0, 0, 2, 0, 0, 0];
    auto source = new MemorySource(file);
    auto signedInfo = inspect(source);
    assert(signedInfo.ok);
    assert(signedInfo.info.representation.samples.numericType == SampleNumericType.signedInteger);
    assert(decodeRegion(source, 0, 0, 1, 1).error == TiffDecodeError.unsupportedLayout);
    file[entry + 8] = 3;
    auto floatingInfo = inspect(source);
    assert(floatingInfo.ok);
    assert(floatingInfo.info.representation.samples.numericType == SampleNumericType.floatingPoint);
    assert(decodeRegion(source, 0, 0, 1, 1).error == TiffDecodeError.unsupportedLayout);

    // A native CFA marker is visible without admitting a CFA pattern or DNG codec.
    file[entry .. entry + 12] = [0x8e, 0x82, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0];
    assert(inspect(source).info.representation.cfa == MetadataState.unsupported);

    auto sink = new MemorySink;
    ubyte[4] pixel = [1, 2, 3, 4];
    assert(writeClassicTiff(sink, TiffWriteInfo(1, 1, 4, 1), pixel[], 4).complete);
    auto tiff = decodeRegion(new MemorySource(sink.data), 0, 0, 1, 1);
    assert(tiff.ok && tiff.region.data == pixel[]);
    assert(tiff.region.info.representation.alpha ==
        AlphaInfo(MetadataState.known, AlphaSignal.unassociated, 3));
}
