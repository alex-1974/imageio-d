/** Common image inspection and owned native reads over transport sources. */
module imageio.read;

import compression.deflate : InflateWorkspace;
import compression.jpeg : JpegLimits = Limits, JpegStatus = Status, MetadataSegment, MutablePlane,
    inspectJpegColorMetadata;
import imageio.format : FormatProbeResult, FormatProbeStatus, ImageFormat,
    probeImageBytes, probeImageFormat;
import imageio.io : ImageReadError;
import imageio.jpeg_io : mapJpegRead;
import imageio.metadata : MetadataLimits, inspectPngRepresentation;
import imageio.png_read : readPng;
import imageio.region : ImagePlane, ImageRegion, ImageRegionInfo, MetadataState,
    PixelLayout, PixelStorage, Rational, SampleFormat, SampleNumericType;
import imageio.tiff : TiffDecodeError, TiffImageInfo, TiffInspectionError,
    TiffScratch, decodeInfo, decodeNativeJpeg, inspectTiff, jpegPlaneRepresentation,
    mapJpegColorMetadata;
import transport : ByteRange, ByteReader, ByteSource, FileReader, FileSource,
    MemorySource, ReadError, ReadFailure, ReadLimits, ReadResult, SourceInfo;

private alias E = ImageReadError;
private alias F = ImageFormat;

/// Rectangle in the source image's full-resolution reference grid.
struct ImageWindow
{
    size_t x, y, width, height;
}

/** Limits for a single inspection or read.

    The encoded-byte limit covers the slice/stream for PNG and JPEG, or
    cumulative requested ranges (including inspection) for TIFF. The
    scratch-byte limit covers variable temporary allocations, including TIFF
    metadata work, but excludes fixed codec workspaces and caller buffers.
    The output-byte limit bounds returned sample storage. The pixel limit
    applies to full-image PNG/JPEG work, or the requested TIFF window.
 */
struct ImageReadLimits
{
    size_t maximumEncodedBytes = 64 * 1024 * 1024;
    size_t maximumScratchBytes = 128 * 1024 * 1024;
    size_t maximumOutputBytes = 128 * 1024 * 1024;
    size_t maximumPixels = 64 * 1024 * 1024;
}

/// Actual codec path taken by the common read API.
enum ImageReadPath : ubyte
{
    none,
    tiffBlocks,       /// Only intersecting TIFF strips/tiles and technical tables.
    fullImageDecode   /// PNG inflate or JPEG entropy decode over the full image.
}

/** Work and output measured for a completed read.
    TIFF counts actual transport bytes and decompressed block bytes (with
    padding). PNG/JPEG count the complete encoded input and full decoded
    sample storage. Returned sample bytes may be smaller after cropping.
 */
struct ImageReadCost
{
    ImageReadPath path;
    ulong encodedBytes;
    ulong decodedBytes;
    size_t outputBytes;
    size_t blocksDecoded;
}

/** Technical source information. Dimensions describe the whole first image.
    TIFF technical fields are available when the detected container is TIFF.
    The PNG colour type is the native IHDR field. No slices borrow the input.
    The initial value has no successful inspection.
 */
struct ImageInspection
{
    ImageReadError error = E.unsupportedFormat;
    ImageFormat format;
    ImageRegionInfo info; /// Whole-image representation and dimensions.
    TiffImageInfo tiff;    /// Technical TIFF facts, including GeoTIFF tags.
    ubyte pngColorType;

    /// Whether the source representation was determined.
    @property bool complete() const @safe pure nothrow @nogc
    {
        return error == E.none;
    }
}

/** Outcome of an owned native read. Failure publishes an empty region.
    The inspection may contain source facts on a decode failure.
 */
struct ImageReadOutcome
{
    ImageInspection inspection;
    ImageRegion region;
    ImageReadCost cost;

    /// Operation status.
    @property ImageReadError error() const @safe pure nothrow @nogc
    {
        return inspection.error;
    }

    /// Whether the operation returned a complete region.
    @property bool complete() const @safe pure nothrow @nogc
    {
        return error == E.none;
    }
}

private enum Operation : ubyte { inspect, whole, region }

/// Inspect encoded memory, a ranged TIFF source, a sequential reader, or a file.
ImageInspection inspectImage(scope const(ubyte)[] encoded,
    ImageReadLimits limits = ImageReadLimits.init) @safe
{
    return readMemory(encoded, Operation.inspect, ImageWindow.init, limits).inspection;
}

/// ditto
ImageInspection inspectImage(ByteSource source, ImageReadLimits limits = ImageReadLimits.init)
@safe
{
    return readRanged(source, Operation.inspect, ImageWindow.init, limits).inspection;
}

/// ditto
ImageInspection inspectImage(ByteReader reader, scope ubyte[] encodedScratch,
    ImageReadLimits limits = ImageReadLimits.init) @safe
{
    return readSequential(reader, encodedScratch, Operation.inspect, ImageWindow.init, limits)
        .inspection;
}

/// ditto
ImageInspection inspectImage(string path, scope ubyte[] encodedScratch = null,
    ImageReadLimits limits = ImageReadLimits.init) @safe
{
    return readFile(path, encodedScratch, Operation.inspect, ImageWindow.init, limits).inspection;
}

/** Read the first image into owned storage.

    TIFF uses ranged reads from a ByteSource or from a file, and can also
    read memory. PNG and JPEG use memory slices or read a file/ByteReader
    into the supplied encodedScratch. The sequential reader starts at the
    image and advances through EOF. When the buffer fills exactly, one extra
    byte is probed to distinguish EOF from a size limit. Neither the encoded
    input nor scratch is retained. JPEG returns native component planes. PNG keeps packed
    indices and sample order. No colour conversion is performed.
 */
ImageReadOutcome readImage(scope const(ubyte)[] encoded,
    ImageReadLimits limits = ImageReadLimits.init) @safe
{
    return readMemory(encoded, Operation.whole, ImageWindow.init, limits);
}

/// ditto
ImageReadOutcome readImage(ByteSource source, ImageReadLimits limits = ImageReadLimits.init)
@safe
{
    return readRanged(source, Operation.whole, ImageWindow.init, limits);
}

/// ditto
ImageReadOutcome readImage(ByteReader reader, scope ubyte[] encodedScratch,
    ImageReadLimits limits = ImageReadLimits.init) @safe
{
    return readSequential(reader, encodedScratch, Operation.whole, ImageWindow.init, limits);
}

/// ditto
ImageReadOutcome readImage(string path, scope ubyte[] encodedScratch = null,
    ImageReadLimits limits = ImageReadLimits.init) @safe
{
    return readFile(path, encodedScratch, Operation.whole, ImageWindow.init, limits);
}

/** Read a nonempty native window. TIFF decodes intersecting blocks.
    The PNG and JPEG overloads decode the whole image and then crop, which
    is reflected in the result cost and charged to the scratch limit.
    JPEG planes retain their native spacing, origin and fractional phase.
 */
ImageReadOutcome readImageRegion(scope const(ubyte)[] encoded, ImageWindow window,
    ImageReadLimits limits = ImageReadLimits.init) @safe
{
    return readMemory(encoded, Operation.region, window, limits);
}

/// ditto
ImageReadOutcome readImageRegion(ByteSource source, ImageWindow window,
    ImageReadLimits limits = ImageReadLimits.init) @safe
{
    return readRanged(source, Operation.region, window, limits);
}

/// ditto
ImageReadOutcome readImageRegion(ByteReader reader, ImageWindow window,
    scope ubyte[] encodedScratch, ImageReadLimits limits = ImageReadLimits.init) @safe
{
    return readSequential(reader, encodedScratch, Operation.region, window, limits);
}

/// ditto
ImageReadOutcome readImageRegion(string path, ImageWindow window,
    scope ubyte[] encodedScratch = null, ImageReadLimits limits = ImageReadLimits.init) @safe
{
    return readFile(path, encodedScratch, Operation.region, window, limits);
}

private bool isTiff(ImageFormat format) @safe pure nothrow @nogc
{
    return format == F.tiff || format == F.bigTiff;
}

private E probeError(FormatProbeStatus status) @safe pure nothrow @nogc
{
    final switch (status)
    {
        case FormatProbeStatus.recognized: return E.none;
        case FormatProbeStatus.unknown, FormatProbeStatus.unavailable: return E.unsupportedFormat;
        case FormatProbeStatus.truncated: return E.truncatedInput;
        case FormatProbeStatus.malformed: return E.malformedInput;
        case FormatProbeStatus.sourceFailure: return E.sourceFailure;
    }
}

private ImageReadOutcome failed(E error, ImageFormat format = F.unknown)
@safe pure nothrow @nogc
{
    return ImageReadOutcome(ImageInspection(error, format));
}

private ImageReadOutcome readMemory(scope const(ubyte)[] encoded, Operation operation,
    ImageWindow window, ImageReadLimits limits) @safe
{
    const probe = probeImageBytes(encoded);
    if (probe.status != FormatProbeStatus.recognized)
        return failed(probeError(probe.status), probe.format);
    if (isTiff(probe.format))
        return readTiffMemory(encoded, probe.format, operation, window, limits);
    if (encoded.length > limits.maximumEncodedBytes)
        return failed(E.sizeLimit, probe.format);

    if (probe.format == F.png)
        return readPngImage(encoded, operation, window, limits);
    return readJpegImage(encoded, operation, window, limits);
}

private ImageReadOutcome readFile(string path, scope ubyte[] encodedScratch,
    Operation operation, ImageWindow window, ImageReadLimits limits) @safe
{
    auto source = new FileSource(path);
    auto ranged = new BoundedSource(source, limits.maximumEncodedBytes);
    const probe = probeImageFormat(ranged);
    if (probe.status != FormatProbeStatus.recognized)
        return failed(ranged.exceeded ? E.sizeLimit : probeError(probe.status), probe.format);
    if (isTiff(probe.format))
        return readTiffImage(ranged, probe.format, operation, window, limits);
    try
    {
        auto reader = new FileReader(path);
        scope (exit) reader.close();
        return readSequential(reader, encodedScratch, operation, window, limits);
    }
    catch (Exception)
    {
        return failed(E.sourceFailure, probe.format);
    }
}

private ImageReadOutcome readSequential(ByteReader reader, scope ubyte[] scratch,
    Operation operation, ImageWindow window, ImageReadLimits limits) @safe
{
    if (reader is null)
        return failed(E.sourceFailure);
    const capacity = scratch.length < limits.maximumEncodedBytes
        ? scratch.length : limits.maximumEncodedBytes;
    const prefix = capacity < 16 ? capacity : 16;
    size_t filled;
    bool eof;
    auto error = fill(reader, scratch[0 .. prefix], filled, eof);
    if (error != E.none)
        return failed(error);
    const probe = probeImageBytes(scratch[0 .. filled]);
    if (isTiff(probe.format))
        return failed(E.unsupportedSourceMode, probe.format);
    if (probe.status != FormatProbeStatus.recognized)
        return failed(filled == capacity && !eof && prefix < 16 ? E.sizeLimit
            : probeError(probe.status), probe.format);

    if (!eof)
    {
        error = fill(reader, scratch[0 .. capacity], filled, eof);
        if (error != E.none)
            return failed(error, probe.format);
        if (!eof)
        {
            // Distinguish an exactly full buffer from an oversized stream.
            ubyte[1] next;
            size_t extra;
            error = fill(reader, next[], extra, eof);
            if (error != E.none || !eof)
                return failed(error == E.none ? E.sizeLimit : error, probe.format);
        }
    }
    return readMemory(scratch[0 .. filled], operation, window, limits);
}

private E fill(ByteReader reader, scope ubyte[] buffer, ref size_t filled, ref bool eof)
@safe
{
    while (filled < buffer.length)
    {
        auto result = reader.read(buffer[filled .. $]);
        if (result.hasError && result.error.kind == ReadError.endOfSource
            && result.error.bytesRead == 0)
        {
            eof = true;
            return E.none;
        }
        if (!result.hasValue || result.value.bytesRead == 0
            || result.value.bytesRead > buffer.length - filled)
            return E.sourceFailure;
        filled += result.value.bytesRead;
    }
    return E.none;
}

private final class BoundedSource : ByteSource
{
    ByteSource base;
    size_t remaining;
    size_t bytesRead;
    bool exceeded;
    ReadError lastError;
    TiffScratch scratch;

    this(ByteSource source, size_t limit) @safe
    {
        base = source;
        remaining = limit;
    }

    override SourceInfo sourceInfo() const @safe { return base.sourceInfo; }

    override ReadResult read(ByteRange range, scope ubyte[] buffer, ReadLimits limits) @safe
    {
        if (!reserve(range.length))
            return ReadResult.failure(ReadFailure(ReadError.limitExceeded));
        auto result = base.read(range, buffer, limits);
        if (result.hasValue && result.value.bytesRead != range.length)
            result = ReadResult.failure(ReadFailure(ReadError.endOfSource, result.value.bytesRead));
        return record(result, range.length);
    }

    override ReadResult readSome(ulong offset, scope ubyte[] buffer, ReadLimits limits) @safe
    {
        if (!reserve(buffer.length))
            return ReadResult.failure(ReadFailure(ReadError.limitExceeded));
        return record(base.readSome(offset, buffer, limits), buffer.length);
    }

    private ReadResult record(ReadResult result, size_t requested) @safe
    {
        if (result.hasValue && result.value.bytesRead <= requested)
            bytesRead += result.value.bytesRead;
        else if (result.hasError)
            lastError = result.error.kind;
        else
        {
            lastError = ReadError.sourceFailure;
            return ReadResult.failure(ReadFailure(lastError));
        }
        return result;
    }

    private bool reserve(size_t bytes) @safe
    {
        if (bytes > remaining)
        {
            exceeded = true;
            return false;
        }
        remaining -= bytes;
        return true;
    }
}

private ImageReadOutcome readRanged(ByteSource source, Operation operation,
    ImageWindow window, ImageReadLimits limits) @safe
{
    if (source is null)
        return failed(E.sourceFailure);
    if (!source.sourceInfo.rangeCapable)
        return failed(E.unsupportedSourceMode);
    auto bounded = new BoundedSource(source, limits.maximumEncodedBytes);
    const probe = probeImageFormat(bounded);
    if (probe.status != FormatProbeStatus.recognized)
        return failed(bounded.exceeded ? E.sizeLimit : probeError(probe.status), probe.format);
    if (!isTiff(probe.format))
        return failed(E.unsupportedSourceMode, probe.format);
    return readTiffImage(bounded, probe.format, operation, window, limits);
}

private ImageReadOutcome readTiffMemory(scope const(ubyte)[] encoded, ImageFormat format,
    Operation operation, ImageWindow window, ImageReadLimits limits) @trusted
{
    // transport's MemorySource stores a slice. Both adapters stay within
    // this synchronous call; neither adapter nor its borrowed bytes is
    // reachable from the result.
    auto source = new BoundedSource(new MemorySource(encoded), limits.maximumEncodedBytes);
    return readTiffImage(source, format, operation, window, limits);
}

private bool windowFits(ImageWindow window, size_t width, size_t height)
@safe pure nothrow @nogc
{
    return window.width != 0 && window.height != 0 && window.x <= width && window.y <= height
        && window.width <= width - window.x && window.height <= height - window.y;
}

private ImageWindow selectWindow(Operation operation, ImageWindow requested, ImageRegionInfo info)
@safe pure nothrow @nogc
{
    return operation == Operation.whole ? ImageWindow(0, 0, info.width, info.height) : requested;
}

private E inspectTiffError(TiffInspectionError error) @safe pure nothrow @nogc
{
    final switch (error)
    {
        case TiffInspectionError.none: return E.none;
        case TiffInspectionError.truncated: return E.truncatedInput;
        case TiffInspectionError.sourceFailure: return E.sourceFailure;
        case TiffInspectionError.unsupportedVersion: return E.unsupportedRepresentation;
        case TiffInspectionError.invalidMagic, TiffInspectionError.invalidByteOrder,
             TiffInspectionError.invalidRange: return E.malformedInput;
    }
}

private E decodeTiffError(TiffDecodeError error) @safe pure nothrow @nogc
{
    final switch (error)
    {
        case TiffDecodeError.none: return E.none;
        case TiffDecodeError.unsupportedFormat: return E.unsupportedFormat;
        case TiffDecodeError.invalidRegion: return E.invalidRegion;
        case TiffDecodeError.unsupportedLayout: return E.unsupportedRepresentation;
        case TiffDecodeError.sourceFailure: return E.sourceFailure;
        case TiffDecodeError.truncated: return E.truncatedInput;
    }
}

private ImageReadOutcome readTiffImage(BoundedSource source, ImageFormat format,
    Operation operation, ImageWindow window, ImageReadLimits limits) @safe
{
    source.scratch = TiffScratch(limits.maximumScratchBytes);
    auto tiff = inspectTiff(source, &source.scratch);
    if (source.exceeded || source.scratch.exceeded || !tiff.ok)
        return failed(source.exceeded || source.scratch.exceeded ? E.sizeLimit
            : inspectTiffError(tiff.error), format);
    const bits = tiff.info.bitsPerSample;
    auto info = ImageRegionInfo(tiff.info.width, tiff.info.height, tiff.info.samplesPerPixel,
        bits == 16 ? SampleFormat.u16 : SampleFormat.u8,
        tiff.info.planarConfiguration == 2 ? PixelLayout.planar : PixelLayout.interleaved);
    info.representation = tiff.info.representation;
    auto result = ImageReadOutcome(ImageInspection(E.none, format, info, tiff.info));
    if (operation == Operation.inspect)
        return result;

    window = selectWindow(operation, window, info);
    if (!windowFits(window, info.width, info.height))
        result.inspection.error = E.invalidRegion;
    else if (info.representation.samples.numericType != SampleNumericType.unsignedInteger
        || (bits != 8 && bits != 16) || info.componentCount == 0 || info.componentCount > 4)
        result.inspection.error = E.unsupportedRepresentation;
    else if (window.width > limits.maximumPixels / window.height
        || window.width > limits.maximumOutputBytes / window.height / info.componentCount / (bits / 8))
        result.inspection.error = E.sizeLimit;
    else
    {
        auto decoded = decodeInfo(source, tiff.info, window.x, window.y,
            window.width, window.height, &source.scratch);
        result.inspection.error = source.exceeded || source.scratch.exceeded ? E.sizeLimit
            : decodeTiffError(decoded.error);
        if (result.inspection.error == E.sourceFailure
            && (source.lastError == ReadError.endOfSource || source.lastError == ReadError.invalidRange))
            result.inspection.error = E.truncatedInput;
        if (result.complete)
        {
            result.region = decoded.region;
            result.cost = ImageReadCost(ImageReadPath.tiffBlocks, source.bytesRead,
                source.scratch.blockBytesDecoded, decoded.region.data.length,
                source.scratch.blocksDecoded);
        }
    }
    return result;
}

private ImageReadOutcome readPngImage(scope const(ubyte)[] encoded, Operation operation,
    ImageWindow window, ImageReadLimits limits) @safe
{
    const png = inspectPngRepresentation(encoded, MetadataLimits(limits.maximumEncodedBytes));
    if (png.error != E.none)
        return failed(png.error, F.png);

    const componentCounts = [1, 0, 3, 1, 2, 0, 4];
    const components = componentCounts[png.colorType];
    const bits = png.representation.samples.bitDepth;
    const pixelBits = bits * components;
    auto info = ImageRegionInfo(png.width, png.height, components,
        bits == 16 ? SampleFormat.u16 : SampleFormat.u8, PixelLayout.interleaved);
    info.representation = png.representation;
    auto result = ImageReadOutcome(ImageInspection(E.none, F.png, info, TiffImageInfo.init,
        png.colorType));
    if (png.interlace != 0)
        result.inspection.error = E.unsupportedRepresentation;
    if (operation == Operation.inspect || !result.complete)
        return result;

    window = selectWindow(operation, window, info);
    if (!windowFits(window, info.width, info.height))
    {
        result.inspection.error = E.invalidRegion;
        return result;
    }

    const fullRow = (cast(ulong)info.width * pixelBits + 7) / 8;
    const row = (cast(ulong)window.width * pixelBits + 7) / 8;
    if (info.width > limits.maximumPixels / info.height
        || row > limits.maximumOutputBytes / window.height
        || fullRow > size_t.max / info.height)
    {
        result.inspection.error = E.sizeLimit;
        return result;
    }
    const fullSize = cast(size_t)(fullRow * info.height);
    const crop = window.width != info.width || window.height != info.height;
    // The existing decoder stages IDAT, the filtered rows and a prior row.
    const extra = fullRow + info.height;
    const budget = limits.maximumScratchBytes;
    if (encoded.length > budget || extra > budget - encoded.length
        || fullSize > (budget - encoded.length - extra) / (crop ? 2 : 1))
    {
        result.inspection.error = E.sizeLimit;
        return result;
    }

    auto pixels = new ubyte[](fullSize);
    InflateWorkspace workspace;
    auto decoded = readPng(encoded, pixels[], cast(size_t)fullRow, workspace, limits.maximumPixels);
    result.inspection.error = decoded.error;
    if (!decoded.complete)
        return result;

    const rowStride = cast(size_t)row;
    if (crop)
        pixels = cropPng(pixels, cast(size_t)fullRow, window, rowStride, cast(uint)pixelBits);
    info.width = window.width;
    info.height = window.height;
    info.rowStrideBytes = rowStride;
    info.sampleStrideBytes = pixelBits / 8;
    result.region = ImageRegion(info, window.x, window.y, pixels, null, PixelStorage.owned);
    result.cost = ImageReadCost(ImageReadPath.fullImageDecode, encoded.length, fullSize,
        pixels.length);
    return result;
}

private ubyte[] cropPng(scope const(ubyte)[] full, size_t fullRow, ImageWindow window,
    size_t rowStride, uint pixelBits) @safe
{
    auto output = new ubyte[](rowStride * window.height);
    foreach (y; 0 .. window.height)
    {
        const input = full[(y + window.y) * fullRow .. (y + window.y + 1) * fullRow];
        auto row = output[y * rowStride .. (y + 1) * rowStride];
        if (pixelBits >= 8)
        {
            const start = window.x * (pixelBits / 8);
            row[] = input[start .. start + rowStride];
        }
        else
        {
            const groups = 8 / pixelBits;
            const mask = (1U << pixelBits) - 1;
            foreach (x; 0 .. window.width)
            {
                const inputX = window.x + x;
                const shift = (groups - 1 - inputX % groups) * pixelBits;
                const sample = (input[inputX / groups] >> shift) & mask;
                row[x / groups] |= cast(ubyte)(sample << ((groups - 1 - x % groups) * pixelBits));
            }
        }
    }
    return output;
}

private ImageReadOutcome readJpegImage(scope const(ubyte)[] encoded, Operation operation,
    ImageWindow window, ImageReadLimits limits) @safe
{
    const codecLimits = JpegLimits(limits.maximumEncodedBytes, limits.maximumPixels);
    MetadataSegment[255] segments;
    const metadata = inspectJpegColorMetadata(encoded, segments[], codecLimits);
    if (!metadata.ok)
        return failed(mapJpegRead(metadata.status), F.jpeg);
    const frame = metadata.frame;
    auto info = ImageRegionInfo(frame.info.width, frame.info.height, frame.info.components,
        SampleFormat.u8, PixelLayout.planar);
    info.representation = jpegPlaneRepresentation;
    info.colorMetadata = mapJpegColorMetadata(metadata.color);
    info.sourceModel = info.colorMetadata.model;
    auto result = ImageReadOutcome(ImageInspection(E.none, F.jpeg, info));
    if (operation == Operation.inspect)
        return result;
    window = selectWindow(operation, window, info);
    if (!windowFits(window, info.width, info.height))
    {
        result.inspection.error = E.invalidRegion;
        return result;
    }

    size_t maxH, maxV;
    foreach (c; 0 .. frame.info.components)
    {
        if (frame.horizontal[c] > maxH) maxH = frame.horizontal[c];
        if (frame.vertical[c] > maxV) maxV = frame.vertical[c];
    }
    ulong fullBytes, outputBytes;
    foreach (c; 0 .. frame.info.components)
    {
        const h = maxH / frame.horizontal[c];
        const v = maxV / frame.vertical[c];
        if (maxH % frame.horizontal[c] || maxV % frame.vertical[c])
        {
            result.inspection.error = E.unsupportedRepresentation;
            return result;
        }
        const plane = componentWindow(window, h, v);
        fullBytes += cast(ulong)((info.width + h - 1) / h) * ((info.height + v - 1) / v);
        outputBytes += cast(ulong)plane.width * plane.height;
    }
    const crop = (window.width != info.width || window.height != info.height);
    const descriptors = frame.info.components * (ImagePlane.sizeof + MutablePlane.sizeof);
    const scratch = limits.maximumScratchBytes;
    if (outputBytes > limits.maximumOutputBytes || descriptors > scratch
        || (crop && fullBytes > scratch - descriptors))
    {
        result.inspection.error = E.sizeLimit;
        return result;
    }
    JpegStatus status;
    auto decoded = decodeNativeJpeg(encoded, codecLimits, status);
    result.inspection.error = mapJpegRead(status);
    if (!result.complete)
        return result;
    if (crop)
        cropJpeg(decoded, window);
    result.region = decoded;
    result.cost = ImageReadCost(ImageReadPath.fullImageDecode, encoded.length, fullBytes,
        cast(size_t)outputBytes);
    return result;
}

private ImageWindow componentWindow(ImageWindow window, size_t h, size_t v)
@safe pure nothrow @nogc
{
    const x = window.x / h;
    const y = window.y / v;
    return ImageWindow(x, y, (window.x + window.width + h - 1) / h - x,
        (window.y + window.height + v - 1) / v - y);
}

private void cropJpeg(ref ImageRegion region, ImageWindow window) @safe
{
    foreach (ref plane; region.planes)
    {
        const h = plane.info.geometry.horizontalFactor;
        const v = plane.info.geometry.verticalFactor;
        const requested = componentWindow(window, h, v);
        auto pixels = new ubyte[](requested.width * requested.height);
        foreach (row; 0 .. requested.height)
        {
            const start = (requested.y + row) * plane.rowStrideBytes + requested.x;
            pixels[row * requested.width .. (row + 1) * requested.width] =
                plane.data[start .. start + requested.width];
        }
        plane.width = requested.width;
        plane.height = requested.height;
        plane.rowStrideBytes = requested.width;
        plane.originX = requested.x;
        plane.originY = requested.y;
        plane.referenceOffsetX = Rational(cast(long)(window.x % h), h);
        plane.referenceOffsetY = Rational(cast(long)(window.y % v), v);
        plane.data = pixels;
    }
    region.originX = window.x;
    region.originY = window.y;
    region.info.width = window.width;
    region.info.height = window.height;
}
