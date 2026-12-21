/** Common image inspection and owned native reads over transport sources. */
module imageio.read;

import imageio.core.selection : tiffEnabled, pngEnabled, jpegEnabled, bmpEnabled, tgaEnabled,
    netpbmEnabled, qoiEnabled;
import imageio.format : FormatProbeStatus, FormatVariant, ImageFormat, QoiColorSpace,
    probeImageBytes, probeImageFormat;
import imageio.io : ImageReadError;
import imageio.region : ImageRegion, ImageRegionInfo;
import imageio.tiff : TiffImageInfo;
static if (tiffEnabled)
{
    import imageio.formats.tiff.reader : readTiffImage, readTiffMemory;
    import imageio.tiff : TiffScratch;
}

import transport : ByteRange, ByteReader, ByteSource, FileReader, FileSource,
    ReadError, ReadFailure, ReadLimits, ReadResult, SourceInfo;

private alias E = ImageReadError;
private alias F = ImageFormat;

/// Rectangle in the source image's full-resolution reference grid.
struct ImageWindow
{
    size_t x, y, width, height;
}

/** Limits for a single inspection or read.

    The encoded-byte limit covers the slice/stream for non-TIFF codecs, or
    cumulative requested ranges (including inspection) for TIFF. The
    scratch-byte limit covers variable temporary allocations, including TIFF
    metadata work, but excludes fixed codec workspaces and caller buffers.
    The output-byte limit bounds returned sample storage. The pixel limit
    applies to full-image PNG/JPEG/QOI work or the requested window for TIFF
    and for uncompressed row reads.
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
    fullImageDecode,  /// PNG inflate or JPEG entropy decode over the full image.
    rasterRows,       /// Direct extraction from uncompressed rows.
    qoiScan,         /// Sequential QOI scan with window-only output.
    animationFrame   /// Full sequence framing scan and one native frame decode.
}

/** Work and output measured for a completed read.
    TIFF counts actual transport bytes and decompressed block bytes (with
    padding). PNG/JPEG count the complete encoded input and full decoded
    sample storage. Uncompressed row readers count the supplied encoded slice
    and only the window samples. QOI counts all reconstructed pixels and
    retains only the requested samples.
 */
struct ImageReadCost
{
    ImageReadPath path;
    ulong encodedBytes;
    ulong decodedBytes;
    size_t outputBytes;
    size_t blocksDecoded;
}

/// Physical storage of the admitted uncompressed raster.
struct RasterStorageInfo
{
    ulong pixelOffset;     /// Offset from the beginning of the supplied file or packed DIB.
    ulong rowStrideBytes;  /// Includes on-disk alignment bytes, when applicable.
    ubyte bitsPerPixel;    /// Includes unused or attribute bits.
    bool topDown;         /// First encoded row is the top row.
    bool rightToLeft;     /// First pixel of each encoded row is the rightmost pixel.
}

/// Physical Netpbm variant and the unscaled maximum sample value.
struct NetpbmImageInfo
{
    FormatVariant variant;
    ushort maxValue; /// PBM uses 1 and stores black as 1, white as 0.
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
    RasterStorageInfo rasterStorage; /// Populated for BMP, DIB, TGA and Netpbm.
    NetpbmImageInfo netpbm;          /// Populated for Netpbm.
    QoiColorSpace qoiColorSpace;     /// Populated for QOI.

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

package(imageio) enum Operation : ubyte { inspect, whole, region }

/// Inspect encoded memory, a ranged TIFF source, a sequential reader, or a file.
ImageInspection inspectImage(scope const(ubyte)[] encoded,
    ImageReadLimits limits = ImageReadLimits.init) @safe
{
    return readMemory(encoded, Operation.inspect, ImageWindow.init, limits).inspection;
}

/// Inspect encoded memory as a specified format. DIB and TGA require this hint.
ImageInspection inspectImage(ImageFormat format, scope const(ubyte)[] encoded,
    ImageReadLimits limits = ImageReadLimits.init) @safe
{
    return readWithFormat(format, encoded, Operation.inspect, ImageWindow.init, limits).inspection;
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
    read memory. Signature-based slice codecs also read a file or ByteReader
    into the supplied encodedScratch. The sequential reader starts at the
    image and advances through EOF. When the buffer fills exactly, one extra
    byte is probed to distinguish EOF from a size limit. Neither the encoded
    input nor scratch is retained. JPEG returns native component planes. PNG keeps packed
    indices and sample order. BMP/DIB/TGA reorder stored BGR bytes into RGB rows.
    No colour conversion is performed.
 */
ImageReadOutcome readImage(scope const(ubyte)[] encoded,
    ImageReadLimits limits = ImageReadLimits.init) @safe
{
    return readMemory(encoded, Operation.whole, ImageWindow.init, limits);
}

/// Read owned samples from an encoded slice with an explicit format hint.
ImageReadOutcome readImage(ImageFormat format, scope const(ubyte)[] encoded,
    ImageReadLimits limits = ImageReadLimits.init) @safe
{
    return readWithFormat(format, encoded, Operation.whole, ImageWindow.init, limits);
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
    BMP, DIB, TGA and Netpbm extract the rectangle directly from encoded rows.
    QOI scans the complete packet stream and retains the requested rectangle.
    The PNG and JPEG overloads decode the whole image and then crop, which
    is reflected in the result cost and charged to the scratch limit.
    JPEG planes retain their native spacing, origin and fractional phase.
 */
ImageReadOutcome readImageRegion(scope const(ubyte)[] encoded, ImageWindow window,
    ImageReadLimits limits = ImageReadLimits.init) @safe
{
    return readMemory(encoded, Operation.region, window, limits);
}

/// Read an owned, top-left-relative window with an explicit format hint.
ImageReadOutcome readImageRegion(ImageFormat format, scope const(ubyte)[] encoded,
    ImageWindow window, ImageReadLimits limits = ImageReadLimits.init) @safe
{
    return readWithFormat(format, encoded, Operation.region, window, limits);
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

package(imageio) ImageReadOutcome failed(E error, ImageFormat format = F.unknown)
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
    return readKnownFormat(probe.format, encoded, operation, window, limits);
}

private ImageReadOutcome readWithFormat(ImageFormat format, scope const(ubyte)[] encoded,
    Operation operation, ImageWindow window, ImageReadLimits limits) @safe
{
    import imageio.format : ImageIODirection, formatCapabilities;
    if (!formatCapabilities(format, ImageIODirection.read).available)
        return failed(E.unsupportedFormat, format);
    if (format != F.dib && format != F.tga)
    {
        const probe = probeImageBytes(encoded);
        if (probe.format == F.unknown && (encoded.length == 0
            || probe.status == FormatProbeStatus.truncated))
            return failed(E.truncatedInput, format);
        if (probe.format != format)
            return failed(E.malformedInput, format);
        if (probe.status != FormatProbeStatus.recognized)
            return failed(probeError(probe.status), format);
    }
    return readKnownFormat(format, encoded, operation, window, limits);
}

private ImageReadOutcome readKnownFormat(ImageFormat format, scope const(ubyte)[] encoded,
    Operation operation, ImageWindow window, ImageReadLimits limits) @safe
{
    static if (tiffEnabled)
        if (isTiff(format))
            return readTiffMemory(encoded, format, operation, window, limits);
    if (encoded.length > limits.maximumEncodedBytes)
        return failed(E.sizeLimit, format);

    static if (pngEnabled)
        if (format == F.png)
        {
            import imageio.formats.png.reader : readPngImage;
            return readPngImage(encoded, operation, window, limits);
        }
    static if (jpegEnabled)
        if (format == F.jpeg)
        {
            import imageio.formats.jpeg.reader : readJpegImage;
            return readJpegImage(encoded, operation, window, limits);
        }
    static if (bmpEnabled)
        if (format == F.bmp || format == F.dib)
        {
            import imageio.formats.bmp.codec : readBmp;
            return readBmp(format, encoded, operation, window, limits);
        }
    static if (tgaEnabled)
        if (format == F.tga)
        {
            import imageio.formats.tga.codec : readTga;
            return readTga(encoded, operation, window, limits);
        }
    static if (netpbmEnabled)
        if (format == F.netpbm)
        {
            import imageio.formats.netpbm.codec : readNetpbm;
            return readNetpbm(encoded, operation, window, limits);
        }
    static if (qoiEnabled)
        if (format == F.qoi)
        {
            import imageio.formats.qoi.codec : readQoi;
            return readQoi(encoded, operation, window, limits);
        }
    return failed(E.unsupportedFormat, format);
}

private ImageReadOutcome readFile(string path, scope ubyte[] encodedScratch,
    Operation operation, ImageWindow window, ImageReadLimits limits) @safe
{
    auto source = new FileSource(path);
    auto ranged = new BoundedSource(source, limits.maximumEncodedBytes);
    const probe = probeImageFormat(ranged);
    if (probe.status != FormatProbeStatus.recognized)
        return failed(ranged.exceeded ? E.sizeLimit : probeError(probe.status), probe.format);
    static if (tiffEnabled)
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
    if (capacity == 0)
        return failed(E.sizeLimit);
    const prefix = capacity < 16 ? capacity : 16;
    size_t filled;
    bool eof;
    auto error = fill(reader, scratch[0 .. prefix], filled, eof);
    if (error != E.none)
        return failed(error);
    const probe = probeImageBytes(scratch[0 .. filled]);
    if (probe.status != FormatProbeStatus.recognized)
        return failed(filled == capacity && !eof && prefix < 16
            && probe.status != FormatProbeStatus.unavailable ? E.sizeLimit
            : probeError(probe.status), probe.format);
    if (isTiff(probe.format))
        return failed(E.unsupportedSourceMode, probe.format);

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

package(imageio) final class BoundedSource : ByteSource
{
    ByteSource base;
    size_t remaining;
    size_t bytesRead;
    bool exceeded;
    ReadError lastError;
    static if (tiffEnabled) TiffScratch scratch;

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
    static if (tiffEnabled)
        if (isTiff(probe.format))
            return readTiffImage(bounded, probe.format, operation, window, limits);
    return failed(E.unsupportedSourceMode, probe.format);
}

package(imageio) bool windowFits(ImageWindow window, size_t width, size_t height)
@safe pure nothrow @nogc
{
    return window.width != 0 && window.height != 0 && window.x <= width && window.y <= height
        && window.width <= width - window.x && window.height <= height - window.y;
}

package(imageio) ImageWindow selectWindow(Operation operation, ImageWindow requested, ImageRegionInfo info)
@safe pure nothrow @nogc
{
    return operation == Operation.whole ? ImageWindow(0, 0, info.width, info.height) : requested;
}
