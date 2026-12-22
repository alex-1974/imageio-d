/** JPEG Read/Write adapter using the released compression-d codec contract. */
module imageio.jpeg_io;

import imageio.core.selection : jpegEnabled;
import imageio.io : ImageReadError;

struct JpegWriteInfo
{
    uint width;
    uint height;
    ubyte components = 3;
}

struct JpegWriteMetadata
{
    const(ubyte)[] exif;
    const(ubyte)[] icc;
}

/** JPEG metadata offsets borrow the encoded input for the call's lifetime. */
struct JpegMetadataInfo
{
    ImageReadError error = ImageReadError.none;
    size_t exifOffset;
    size_t exifLength;
    size_t iccBytes;
    ubyte iccSegments;
    size_t opaqueSegments;
    size_t opaqueBytes;
    size_t containerLossSegments;
    size_t containerLossBytes;

    @property bool complete() const @safe pure nothrow @nogc
    { return error == ImageReadError.none; }
}

static if (jpegEnabled):

import compression.jpeg : Info, Limits, EncodeOptions, Sampling, Result,
    encodeJpeg, decodeJpeg, Status, EncodeMetadata,
    JpegMetadataPolicy = MetadataPolicy, MetadataSegment,
    inspectJpegMetadata;
import transport : ByteSink;
import imageio.io : ImageReadResult, ImageWriteError,
    ImageWriteOptions, ImageWriteResult, MetadataDisposition, MetadataPolicy,
    mapSinkFailure;

private ImageWriteError mapWrite(Status status) @safe pure nothrow @nogc
{
    final switch (status)
    {
        case Status.ok: return ImageWriteError.none;
        case Status.unsupported: return ImageWriteError.unsupportedRepresentation;
        case Status.invalid: return ImageWriteError.unsupportedRepresentation;
        case Status.limit: return ImageWriteError.outputLimitExceeded;
        case Status.destinationTooSmall: return ImageWriteError.sinkFailure;
        case Status.truncated: return ImageWriteError.truncatedInput;
    }
}

package(imageio) ImageReadError mapJpegRead(Status status) @safe pure nothrow @nogc
{
    final switch (status)
    {
        case Status.ok: return ImageReadError.none;
        case Status.invalid: return ImageReadError.malformedInput;
        case Status.truncated: return ImageReadError.truncatedInput;
        case Status.unsupported: return ImageReadError.unsupportedRepresentation;
        case Status.limit: return ImageReadError.sizeLimit;
        case Status.destinationTooSmall: return ImageReadError.sizeLimit;
    }
}

/** Inspect EXIF/ICC without applying orientation or colour semantics.
 *
 * Metadata offsets borrow the encoded input for the call's lifetime.
 */
JpegMetadataInfo inspectJpeg(scope const(ubyte)[] encoded,
    scope MetadataSegment[] segments, Limits limits = Limits.init)
@safe pure nothrow @nogc
{
    auto result = inspectJpegMetadata(encoded, segments, limits);
    return JpegMetadataInfo(mapJpegRead(result.status), result.exifOffset,
        result.exifLength, result.iccBytes, result.iccSegments,
        result.opaqueSegments, result.opaqueBytes,
        result.containerLossSegments, result.containerLossBytes);
}

/** Encode baseline gray/RGB JPEG into a sink with explicit quality policy. */
ImageWriteResult writeJpeg(ByteSink sink, JpegWriteInfo info,
    scope const(ubyte)[] source, size_t rowStride, ubyte quality = 75,
    Sampling sampling = Sampling.s444,
    ImageWriteOptions options = ImageWriteOptions.init,
    JpegWriteMetadata metadata = JpegWriteMetadata.init) @safe
{
    return writeBaselineJpeg(sink, info, source, rowStride, quality, sampling,
        0, options, metadata);
}

package(imageio) ImageWriteResult writeBaselineJpeg(ByteSink sink, JpegWriteInfo info,
    scope const(ubyte)[] source, size_t rowStride, ubyte quality, Sampling sampling,
    ushort restartInterval, ImageWriteOptions options, scope JpegWriteMetadata metadata) @safe
{
    const hasMetadata = metadata.exif.length != 0 || metadata.icc.length != 0;
    if (hasMetadata && options.metadata != MetadataPolicy.allowLoss)
        return ImageWriteResult(ImageWriteError.metadataRejected);
    if (info.components != 1 && info.components != 3)
        return ImageWriteResult(ImageWriteError.unsupportedRepresentation);
    if (info.width == 0 || info.height == 0)
        return ImageWriteResult(ImageWriteError.invalidDimensions);
    if (info.width > ushort.max || info.height > ushort.max
        || metadata.exif.length > 65533 || metadata.icc.length > 65519 * 255)
        return ImageWriteResult(ImageWriteError.unsupportedRepresentation);
    if (sampling > Sampling.s420 || (info.components == 1 && sampling != Sampling.s444))
        return ImageWriteResult(ImageWriteError.unsupportedRepresentation);
    if (cast(ulong)info.width * info.height > Limits.init.maxPixels)
        return ImageWriteResult(ImageWriteError.outputLimitExceeded);
    const rowBytes = cast(size_t)info.width * info.components;
    if (rowStride < rowBytes || rowBytes > source.length
        || info.height - 1 > (source.length - rowBytes) / rowStride)
        return ImageWriteResult(ImageWriteError.truncatedInput);
    // The pinned encoder requires a conservative buffer for all padded MCUs
    // up front. Match its bound, including metadata segment framing.
    const horizontal = sampling == Sampling.s444 ? 1 : 2;
    const vertical = sampling == Sampling.s420 ? 2 : 1;
    const mcuWidth = 8 * horizontal, mcuHeight = 8 * vertical;
    const across = (info.width + mcuWidth - 1) / mcuWidth;
    const down = (info.height + mcuHeight - 1) / mcuHeight;
    const blocksPerMcu = info.components == 1 ? 1 : horizontal * vertical + 2;
    const exifBytes = metadata.exif.length ? metadata.exif.length + 4UL : 0;
    const iccBytes = metadata.icc.length + ((metadata.icc.length + 65518) / 65519) * 18UL;
    const capacity = 1024 + cast(ulong)across * down * blocksPerMcu * 512 + exifBytes + iccBytes;
    if (capacity > Limits.init.maxFileBytes || capacity > options.maximumOutputBytes)
        return ImageWriteResult(ImageWriteError.outputLimitExceeded);
    auto output = new ubyte[](cast(size_t)capacity);
    auto codec = encodeJpeg(Info(info.width, info.height, info.components), source,
        rowStride, output[], EncodeOptions(quality, sampling,
            restartInterval, hasMetadata ? JpegMetadataPolicy.copy
                : JpegMetadataPolicy.reject),
        EncodeMetadata(metadata.exif, metadata.icc));
    if (codec.status == Status.destinationTooSmall)
        return ImageWriteResult(ImageWriteError.outputLimitExceeded);
    if (!codec.ok) return ImageWriteResult(mapWrite(codec.status));
    auto written = sink.write(output[0 .. codec.written]);
    if (written.hasError) return mapSinkFailure(written.error().bytesWritten, written.error().kind);
    if (written.value().bytesWritten != codec.written)
        return ImageWriteResult(ImageWriteError.sinkFailure, written.value().bytesWritten);
    return ImageWriteResult(ImageWriteError.none, codec.written,
        hasMetadata ? MetadataDisposition.preserved : MetadataDisposition.notApplicable);
}

/** Decode baseline JPEG into caller-provided interleaved UInt8 output.
    The input and destination are used only during the call.
 */
ImageReadResult readJpeg(scope const(ubyte)[] encoded, scope ubyte[] destination,
    size_t rowStride, Limits limits = Limits.init) @safe
{
    auto codec = decodeJpeg(encoded, destination, rowStride, limits);
    return ImageReadResult(mapJpegRead(codec.status), codec.written);
}

version (unittest)
{
    @safe unittest
    {
        import transport : MemorySink;
        import imageio.io : ImageWriteOptions, MetadataPolicy;
        ubyte[12] pixels = [255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255];
        auto sink = new MemorySink();
        auto written = writeJpeg(sink, JpegWriteInfo(2, 2, 3), pixels[], 6,
            75, Sampling.s444, ImageWriteOptions(MetadataPolicy.rejectLoss, 1 << 20));
        assert(written.complete && written.bytesWritten == sink.data.length);
        ubyte[12] decoded;
        auto read = readJpeg(sink.data, decoded[], 6);
        assert(read.complete && read.bytesProduced == decoded.length);
    }

    @safe unittest
    {
        import transport : MemorySink;
        ubyte[3] pixels = [1, 2, 3];
        auto sink = new MemorySink();
        auto limited = writeJpeg(sink, JpegWriteInfo(1, 1, 3), pixels[], 3,
            75, Sampling.s444, ImageWriteOptions(MetadataPolicy.rejectLoss, 1));
        assert(limited.error == ImageWriteError.outputLimitExceeded);
        auto rejected = writeJpeg(sink, JpegWriteInfo(1, 1, 3), pixels[], 3,
            75, Sampling.s444, ImageWriteOptions(MetadataPolicy.rejectLoss, 4096),
            JpegWriteMetadata([cast(ubyte)'E'], null));
        assert(rejected.error == ImageWriteError.metadataRejected);
    }

    @safe unittest
    {
        import transport : ByteSink, WriteError, WriteFailure, WriteLimits,
            WriteResult;
        class FailingSink : ByteSink
        {
            size_t accepted;
            this(size_t accepted) @safe { this.accepted = accepted; }
            WriteResult write(scope const(ubyte)[] source,
                WriteLimits limits = WriteLimits.init) @safe
            {
                return WriteResult.failure(WriteFailure(
                    WriteError.destinationFailure,
                    accepted < source.length ? accepted : source.length));
            }
        }
        ubyte[3] pixel = [1, 2, 3];
        auto result = writeJpeg(new FailingSink(7),
            JpegWriteInfo(1, 1, 3), pixel[], 3);
        assert(result.error == ImageWriteError.sinkFailure);
        assert(result.bytesWritten == 7);
    }

    @safe unittest
    {
        import transport : MemorySink;
        ubyte[3] pixel = [1, 2, 3];
        immutable ubyte[6] exif = ['E', 'x', 'i', 'f', 0, 0];
        auto sink = new MemorySink();
        auto written = writeJpeg(sink, JpegWriteInfo(1, 1, 3), pixel[], 3,
            75, Sampling.s444, ImageWriteOptions(MetadataPolicy.allowLoss, 4096),
            JpegWriteMetadata(exif[], null));
        assert(written.complete);
        MetadataSegment[1] segments;
        auto metadata = inspectJpeg(sink.data, segments[]);
        assert(metadata.complete);
        assert(metadata.exifLength == exif.length);
    }
}
