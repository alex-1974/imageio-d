/** Narrow classic-TIFF writer for the release read/write gate.
 *
 * This writer emits little-endian, chunky, uncompressed classic TIFF. It
 * preserves caller-provided UInt8/UInt16 interleaved samples and does not
 * perform colour, NoData or CRS conversion. Broader TIFF write variants stay
 * unsupported until their independent gates pass.
 */
module imageio.tiff_write;

import transport : ByteSink;
import compression.jpeg : Sampling;
import imageio.core.selection : tiffEnabled, pngEnabled, jpegEnabled, bmpEnabled, tgaEnabled,
    netpbmEnabled, qoiEnabled;
import imageio.format : ImageFormat, QoiColorSpace, isCodecDisabled;
import imageio.jpeg_io : JpegWriteMetadata;
import imageio.region : ByteOrder, SourceModel;
import imageio.io : ImageWriteError, ImageWriteOptions, ImageWriteResult,
    ImageWriteFormat, ImageWriteRequest, MetadataDisposition, MetadataPolicy, writeAtomically;

struct TiffWriteInfo
{
    uint width;
    uint height;
    ubyte channels;
    ubyte sampleBytes;
    uint rowsPerStrip;
}

/** Raw technical TIFF metadata; values are copied without CRS interpretation. */
struct TiffWriteMetadata
{
    const(ubyte)[] noDataAscii;
    const(ushort)[] geoKeyDirectory;
}

struct TiffWriteRequirements
{
    ImageWriteError error = ImageWriteError.none;
    size_t rowBytes;
    size_t fileBytes;
    size_t pixelOffset;
    size_t noDataOffset;
    size_t geoKeyOffset;
    size_t stripOffsetsOffset;
    size_t stripCountsOffset;
    uint stripCount;
    @property bool valid() const @safe pure nothrow @nogc
    { return error == ImageWriteError.none; }
}

static if (tiffEnabled)
{
    import std.algorithm.searching : canFind;
    import imageio.io : mapSinkFailure;

    private void put16(scope ubyte[] output, size_t p, ushort value)
    @safe pure nothrow @nogc
    { output[p] = cast(ubyte)value; output[p + 1] = cast(ubyte)(value >> 8); }

    private void put32(scope ubyte[] output, size_t p, uint value)
    @safe pure nothrow @nogc
    { put16(output, p, cast(ushort)value); put16(output, p + 2, cast(ushort)(value >> 16)); }

    TiffWriteRequirements tiffWriteRequirements(TiffWriteInfo info,
        scope TiffWriteMetadata metadata = TiffWriteMetadata.init)
    @safe pure nothrow @nogc
    {
        if (info.width == 0 || info.height == 0 || info.channels < 1
            || info.channels > 4 || (info.sampleBytes != 1 && info.sampleBytes != 2))
            return TiffWriteRequirements(ImageWriteError.unsupportedRepresentation);
        const pixelBytes = cast(size_t)info.channels * info.sampleBytes;
        if (info.width > size_t.max / pixelBytes)
            return TiffWriteRequirements(ImageWriteError.outputLimitExceeded);
        const rowBytes = cast(size_t)info.width * pixelBytes;
        const rowsPerStrip = info.rowsPerStrip == 0 ? info.height : info.rowsPerStrip;
        if (rowsPerStrip == 0 || rowsPerStrip > info.height)
            return TiffWriteRequirements(ImageWriteError.unsupportedRepresentation);
        const stripCount = (info.height - 1) / rowsPerStrip + 1;
        const baseEntries = info.channels == 2 || info.channels == 4 ? 11U : 10U;
        const entries = baseEntries + (metadata.noDataAscii.length != 0 ? 1U : 0U)
            + (metadata.geoKeyDirectory.length != 0 ? 1U : 0U);
        const ifdEnd = 8 + 2 + entries * 12 + 4;
        const bitsBytes = info.channels > 2 ? info.channels * 2U : 0U;
        const stripOffsetsOffset = ifdEnd + bitsBytes;
        if (stripCount > (size_t.max - stripOffsetsOffset) / 8
            || metadata.noDataAscii.length >= uint.max
            || metadata.geoKeyDirectory.length > uint.max / 2)
            return TiffWriteRequirements(ImageWriteError.outputLimitExceeded);
        const stripCountsOffset = stripOffsetsOffset + cast(size_t)stripCount * 4;
        const metadataStart = stripCountsOffset + cast(size_t)stripCount * 4;
        const noDataLength = metadata.noDataAscii.length == 0 ? 0
            : metadata.noDataAscii.length + 1;
        const geoKeyLength = metadata.geoKeyDirectory.length * 2;
        const externalNoData = noDataLength > 4 ? noDataLength : 0;
        const externalGeoKeys = geoKeyLength > 4 ? geoKeyLength : 0;
        if (metadataStart > uint.max || externalNoData > uint.max - metadataStart
            || externalGeoKeys > uint.max - metadataStart - externalNoData)
            return TiffWriteRequirements(ImageWriteError.outputLimitExceeded);
        // The value field ends just before the next entry or the next-IFD pointer.
        const lastValueField = ifdEnd - 8;
        const noDataOffset = noDataLength == 0 ? 0
            : externalNoData != 0 ? metadataStart : lastValueField;
        const geoKeyOffset = geoKeyLength == 0 ? 0
            : externalGeoKeys != 0 ? metadataStart + externalNoData
            : lastValueField - (noDataLength != 0 ? 12 : 0);
        const pixelOffset = metadataStart + externalNoData + externalGeoKeys;
        if (info.height > (uint.max - pixelOffset) / rowBytes)
            return TiffWriteRequirements(ImageWriteError.outputLimitExceeded);
        const pixelTotal = cast(size_t)info.height * rowBytes;
        return TiffWriteRequirements(ImageWriteError.none, rowBytes,
            pixelOffset + pixelTotal, pixelOffset, noDataOffset, geoKeyOffset,
            stripOffsetsOffset, stripCountsOffset, stripCount);
    }

    private void entry(scope ubyte[] output, ref size_t p, ushort tag, ushort kind,
        uint count, uint value) @safe pure nothrow @nogc
    {
        put16(output, p, tag); put16(output, p + 2, kind);
        put32(output, p + 4, count); put32(output, p + 8, value); p += 12;
    }

    private void encodeClassicTiff(TiffWriteInfo info, scope TiffWriteMetadata metadata,
        scope const(ubyte)[] source, size_t rowStride, scope ubyte[] output,
        TiffWriteRequirements req)
    @safe pure nothrow @nogc
    {
        output[0 .. req.fileBytes] = 0;
        output[0] = 'I'; output[1] = 'I'; put16(output, 2, 42); put32(output, 4, 8);
        const baseEntries = info.channels == 2 || info.channels == 4 ? 11U : 10U;
        const entries = baseEntries + (metadata.noDataAscii.length != 0 ? 1U : 0U)
            + (metadata.geoKeyDirectory.length != 0 ? 1U : 0U);
        put16(output, 8, cast(ushort)entries); size_t p = 10;
        const bits = cast(uint)info.sampleBytes * 8;
        const bitsOffset = 8 + 2 + entries * 12 + 4;
        entry(output, p, 256, 4, 1, info.width); entry(output, p, 257, 4, 1, info.height);
        entry(output, p, 258, 3, info.channels,
            info.channels == 1 ? bits : info.channels == 2 ? bits | (bits << 16)
            : cast(uint)bitsOffset);
        entry(output, p, 259, 3, 1, 1);
        entry(output, p, 262, 3, 1, info.channels <= 2 ? 1U : 2U);
        entry(output, p, 273, 4, req.stripCount,
            req.stripCount == 1 ? cast(uint)req.pixelOffset
                : cast(uint)req.stripOffsetsOffset);
        const rowsPerStrip = info.rowsPerStrip == 0 ? info.height : info.rowsPerStrip;
        entry(output, p, 277, 3, 1, info.channels);
        entry(output, p, 278, 4, 1, rowsPerStrip);
        entry(output, p, 279, 4, req.stripCount,
            req.stripCount == 1 ? cast(uint)(req.rowBytes * info.height)
                : cast(uint)req.stripCountsOffset);
        entry(output, p, 284, 3, 1, 1);
        if (info.channels == 2 || info.channels == 4)
            entry(output, p, 338, 3, 1, 2);
        if (metadata.geoKeyDirectory.length != 0)
            entry(output, p, 34735, 3, cast(uint)metadata.geoKeyDirectory.length,
                metadata.geoKeyDirectory.length > 2 ? cast(uint)req.geoKeyOffset : 0);
        if (metadata.noDataAscii.length != 0)
            entry(output, p, 42113, 2, cast(uint)(metadata.noDataAscii.length + 1),
                metadata.noDataAscii.length > 3 ? cast(uint)req.noDataOffset : 0);
        put32(output, p, 0);
        foreach (uint strip; 0 .. req.stripCount)
        {
            const firstRow = cast(size_t)strip * rowsPerStrip;
            const remaining = info.height - firstRow;
            const rows = rowsPerStrip > remaining ? remaining : rowsPerStrip;
            put32(output, req.stripOffsetsOffset + strip * 4,
                cast(uint)(req.pixelOffset + firstRow * req.rowBytes));
            put32(output, req.stripCountsOffset + strip * 4,
                cast(uint)(rows * req.rowBytes));
        }
        if (info.channels > 2)
            foreach (size_t i; 0 .. info.channels) put16(output, bitsOffset + i * 2, cast(ushort)bits);
        if (metadata.noDataAscii.length != 0)
        {
            output[req.noDataOffset .. req.noDataOffset + metadata.noDataAscii.length] =
                metadata.noDataAscii;
            output[req.noDataOffset + metadata.noDataAscii.length] = 0;
        }
        if (metadata.geoKeyDirectory.length != 0)
            foreach (size_t i; 0 .. metadata.geoKeyDirectory.length)
                put16(output, req.geoKeyOffset + i * 2, metadata.geoKeyDirectory[i]);
        foreach (size_t y; 0 .. info.height)
            output[req.pixelOffset + y * req.rowBytes .. req.pixelOffset + (y + 1) * req.rowBytes] =
                source[y * rowStride .. y * rowStride + req.rowBytes];
    }

    /** Encode the qualified classic-TIFF subset into a caller-owned sink. */
    ImageWriteResult writeClassicTiff(ByteSink sink, TiffWriteInfo info,
        scope const(ubyte)[] source, size_t rowStride,
        ImageWriteOptions options = ImageWriteOptions.init,
        scope TiffWriteMetadata metadata = TiffWriteMetadata.init) @safe
    {
        auto req = tiffWriteRequirements(info, metadata);
        if (!req.valid) return ImageWriteResult(req.error);
        if (rowStride < req.rowBytes || (info.height > 1
            && rowStride > (size_t.max - req.rowBytes) / (info.height - 1))
            || cast(size_t)(info.height - 1) * rowStride + req.rowBytes > source.length)
            return ImageWriteResult(ImageWriteError.truncatedInput);
        if (req.fileBytes > options.maximumOutputBytes)
            return ImageWriteResult(ImageWriteError.outputLimitExceeded);
        auto encoded = new ubyte[](req.fileBytes);
        encodeClassicTiff(info, metadata, source, rowStride, encoded, req);
        auto written = sink.write(encoded[]);
        if (written.hasError) return mapSinkFailure(written.error().bytesWritten, written.error().kind);
        if (written.value().bytesWritten != encoded.length)
            return ImageWriteResult(ImageWriteError.sinkFailure, written.value().bytesWritten);
        const hasMetadata = metadata.noDataAscii.length != 0
            || metadata.geoKeyDirectory.length != 0;
        return ImageWriteResult(ImageWriteError.none, encoded.length,
            hasMetadata ? MetadataDisposition.preserved : MetadataDisposition.notApplicable);
    }

    /** Atomically write the bounded classic-TIFF subset to a filesystem path. */
    ImageWriteResult writeClassicTiffFile(string path, TiffWriteInfo info,
        scope const(ubyte)[] source, size_t rowStride,
        ImageWriteOptions options = ImageWriteOptions.init,
        scope TiffWriteMetadata metadata = TiffWriteMetadata.init) @safe
    {
        return writeAtomically(path, (ByteSink sink) @safe {
            return writeClassicTiff(sink, info, source, rowStride, options, metadata);
        });
    }
}

/** Format-neutral bounded writer entry point. */
ImageWriteResult writeImage(ByteSink sink, ImageWriteRequest request,
    ImageWriteOptions options = ImageWriteOptions.init) @safe
{
    if (request.format != ImageWriteFormat.tiff)
        return ImageWriteResult(ImageWriteError.unsupportedRepresentation);
    static if (tiffEnabled)
        return writeClassicTiff(sink,
            TiffWriteInfo(request.width, request.height, request.channels,
                request.sampleBytes, request.rowsPerStrip), request.source, request.rowStride, options);
    else
        return ImageWriteResult(ImageWriteError.unsupportedFormat);
}

/** Format-neutral bounded writer entry point with atomic file publication. */
ImageWriteResult writeImageFile(string path, ImageWriteRequest request,
    ImageWriteOptions options = ImageWriteOptions.init) @safe
{
    static if (tiffEnabled)
        return writeAtomically(path, (ByteSink sink) @safe {
            return writeImage(sink, request, options);
        });
    else
        return writeImage(null, request, options);
}

/** Native input for a common encoder call.
    TIFF and PNG take interleaved byte rows or the PNG packing selected in
    the options. UInt16 TIFF requires little-endian bytes and UInt16 PNG
    requires big-endian bytes. JPEG takes UInt8 gray or explicit RGB rows.
    BMP/DIB take UInt8 RGB. TGA takes UInt8 gray, RGB or straight RGBA.
    BMP/DIB/TGA input starts at the top-left in every storage direction.
    Netpbm inputs use packed MSB-first PBM bits or native UInt8/big-endian UInt16.
    QOI takes UInt8 RGB or straight RGBA rows.
 */
struct ImageEncodeRequest
{
    ImageFormat format;
    uint width, height;
    ubyte components = 1;
    ubyte bitDepth = 8;
    ByteOrder byteOrder;
    SourceModel model; /// JPEG colour input must explicitly declare RGB.
}

/// PNG IHDR colour types used by the bounded encoder.
enum PngColorType : ubyte { gray = 0, rgb = 2, palette = 3, grayAlpha = 4, rgba = 6 }

/// Options for TIFF or BigTIFF strip encoding.
struct TiffEncodeOptions
{
    uint rowsPerStrip;
    TiffWriteMetadata metadata;
}

/// Options for native PNG rows and explicit palette/text payloads.
struct PngEncodeOptions
{
    PngColorType colorType;
    const(ubyte)[] palette;
    const(ubyte)[] textKeyword;
    const(ubyte)[] textValue;
}

/// JPEG encoding controls for gray or RGB rows.
struct JpegEncodeOptions
{
    ubyte quality = 75;
    Sampling sampling;
    ushort restartInterval;
    JpegWriteMetadata metadata;
}

/// Windows BMP or packed DIB storage choices for UInt8 RGB input.
struct BmpEncodeOptions
{
    bool topDown;          /// Use a negative height and write the first row at the top.
    bool use32BitStorage;  /// Store BGRX with a zero unused byte per pixel.
}

/// TGA storage direction. Input rows always start at the upper left.
struct TgaEncodeOptions
{
    bool bottomUp;
    bool rightToLeft;
    bool use32BitStorage;  /// Store RGB as BGRX. RGBA always uses 32 bits.
}

/// Maximum native Netpbm sample value. Zero uses the full range of the requested depth.
struct NetpbmEncodeOptions
{
    ushort maxValue;
}

/// QOI colour-space declaration for otherwise unchanged input samples.
struct QoiEncodeOptions
{
    QoiColorSpace colorSpace;
}

/** Direction- and format-specific write options.
    Set hasUnmappedMetadata if the source carries metadata omitted by the
    selected writer. The shared policy rejects that loss by default, or
    reports it explicitly when allowed. Values in the target-specific
    metadata fields are explicit requests to encode those values.
 */
struct ImageEncodeOptions
{
    ImageWriteOptions sharedOptions;
    bool hasUnmappedMetadata;
    TiffEncodeOptions tiff;
    PngEncodeOptions png;
    JpegEncodeOptions jpeg;
    BmpEncodeOptions bmp;
    TgaEncodeOptions tga;
    NetpbmEncodeOptions netpbm;
    QoiEncodeOptions qoi;
}

/** Encode to a sink with explicit format, native layout and metadata policy.
    TIFF/BigTIFF in this overload write uncompressed strips. The tiled
    BigTIFF encoders remain available separately. The sink may already
    have accepted a prefix on I/O failure; pixels and options are call-scoped.
 */
ImageWriteResult writeImage(ByteSink sink, ImageEncodeRequest request,
    scope const(ubyte)[] pixels, size_t rowStride,
    scope ImageEncodeOptions options = ImageEncodeOptions.init) @safe
{
    if (isCodecDisabled(request.format))
        return ImageWriteResult(ImageWriteError.unsupportedFormat);
    if (sink is null)
        return ImageWriteResult(ImageWriteError.sinkFailure);
    if (options.hasUnmappedMetadata && options.sharedOptions.metadata == MetadataPolicy.rejectLoss)
        return ImageWriteResult(ImageWriteError.metadataRejected);
    auto codecOptions = options.sharedOptions;
    // Explicit target metadata is allowed. Unmapped source metadata has
    // already been checked above and is reported on a complete encode.
    codecOptions.metadata = MetadataPolicy.allowLoss;
    auto result = encodeToSink(sink, request, pixels, rowStride, options, codecOptions);
    if (result.complete && options.hasUnmappedMetadata)
        result.metadata = result.metadata == MetadataDisposition.preserved
            ? MetadataDisposition.partiallyPreserved : MetadataDisposition.discarded;
    return result;
}

/// Encode via the same sink dispatch and publish the file atomically.
ImageWriteResult writeImageFile(string path, ImageEncodeRequest request,
    scope const(ubyte)[] pixels, size_t rowStride,
    scope ImageEncodeOptions options = ImageEncodeOptions.init) @safe
{
    if (isCodecDisabled(request.format))
        return ImageWriteResult(ImageWriteError.unsupportedFormat);
    return writeAtomically(path, (ByteSink sink) @safe {
        return writeImage(sink, request, pixels, rowStride, options);
    });
}

private ImageWriteResult encodeToSink(ByteSink sink, ImageEncodeRequest request,
    scope const(ubyte)[] pixels, size_t rowStride, scope ImageEncodeOptions options,
    ImageWriteOptions codecOptions) @safe
{
    switch (request.format)
    {
        static if (tiffEnabled)
        {
            case ImageFormat.tiff, ImageFormat.bigTiff:
                import imageio.formats.tiff.writer : encodeTiff;
                return encodeTiff(sink, request, pixels, rowStride, options, codecOptions);
        }
        static if (pngEnabled)
        {
            case ImageFormat.png:
                import imageio.formats.png.writer : encodePng;
                return encodePng(sink, request, pixels, rowStride, options, codecOptions);
        }
        static if (jpegEnabled)
        {
            case ImageFormat.jpeg:
                import imageio.formats.jpeg.writer : encodeJpeg;
                return encodeJpeg(sink, request, pixels, rowStride, options, codecOptions);
        }
        static if (bmpEnabled)
        {
            case ImageFormat.bmp, ImageFormat.dib:
                import imageio.formats.bmp.codec : writeBmp;
                return writeBmp(sink, request, pixels, rowStride, options.bmp, codecOptions);
        }
        static if (tgaEnabled)
        {
            case ImageFormat.tga:
                import imageio.formats.tga.codec : writeTga;
                return writeTga(sink, request, pixels, rowStride, options.tga, codecOptions);
        }
        static if (netpbmEnabled)
        {
            case ImageFormat.netpbm:
                import imageio.formats.netpbm.codec : writeNetpbm;
                return writeNetpbm(sink, request, pixels, rowStride, options.netpbm, codecOptions);
        }
        static if (qoiEnabled)
        {
            case ImageFormat.qoi:
                import imageio.formats.qoi.codec : writeQoi;
                return writeQoi(sink, request, pixels, rowStride, options.qoi, codecOptions);
        }
        default:
            return ImageWriteResult(ImageWriteError.unsupportedFormat);
    }
}

static if (tiffEnabled)
version (unittest)
{
    private void checkStripFields(scope const(ubyte)[] encoded, bool bigTiff,
        scope const(ubyte)[] pixels, scope const(size_t)[] expectedByteCounts) @safe
    {
        ulong readLittleEndian(size_t offset, size_t width) @safe
        {
            ulong value;
            foreach (i; 0 .. width)
                value |= cast(ulong)encoded[offset + i] << (8 * i);
            return value;
        }

        const valueWidth = bigTiff ? 8 : 4;
        const directoryCountWidth = bigTiff ? 8 : 2;
        const entryWidth = 4 + 2 * valueWidth;
        const directory = cast(size_t)readLittleEndian(valueWidth, valueWidth);
        const entries = readLittleEndian(directory, directoryCountWidth);
        ulong offsetsField;
        ulong byteCountsField;
        size_t entryOffset = directory + directoryCountWidth;
        foreach (entryIndex; 0 .. entries)
        {
            const tag = readLittleEndian(entryOffset, 2);
            if (tag == 273 || tag == 279)
            {
                assert(readLittleEndian(entryOffset + 2, 2) == (bigTiff ? 16 : 4));
                assert(readLittleEndian(entryOffset + 4, valueWidth) == expectedByteCounts.length);
                const value = readLittleEndian(entryOffset + 4 + valueWidth, valueWidth);
                if (tag == 273)
                    offsetsField = value;
                else
                    byteCountsField = value;
            }
            entryOffset += entryWidth;
        }
        assert(offsetsField > 0 && byteCountsField > 0);
        // A single LONG or LONG8 fits in the directory entry. Multiple values
        // are stored in tables addressed by the directory entries.
        const singleStrip = expectedByteCounts.length == 1;
        if (!singleStrip)
        {
            const tableBytes = expectedByteCounts.length * valueWidth;
            foreach (tableOffset; [offsetsField, byteCountsField])
                assert(tableOffset <= encoded.length && tableBytes <= encoded.length - tableOffset);
        }

        size_t firstByte;
        foreach (index, expectedByteCount; expectedByteCounts)
        {
            const entry = index * valueWidth;
            const stripOffset = singleStrip ? offsetsField
                : readLittleEndian(cast(size_t)offsetsField + entry, valueWidth);
            const stripByteCount = singleStrip ? byteCountsField
                : readLittleEndian(cast(size_t)byteCountsField + entry, valueWidth);
            assert(stripByteCount == expectedByteCount);
            assert(stripOffset > 0 && stripOffset <= encoded.length
                && stripByteCount <= encoded.length - stripOffset);
            assert(encoded[cast(size_t)stripOffset .. cast(size_t)(stripOffset + stripByteCount)]
                == pixels[firstByte .. firstByte + expectedByteCount]);
            firstByte += expectedByteCount;
        }
        assert(firstByte == pixels.length);
    }

    @safe unittest
    {
        import imageio.read : ImageReadPath, readImage;
        import transport : MemorySink;

        enum width = 3U, height = 2U;
        immutable ubyte[12] pixels = [0x12, 0x34, 0x56, 0xab, 0xcd, 0xef,
            0xff, 0x7f, 0x00, 0x80, 0x01, 0x00];
        foreach (format; [ImageFormat.tiff, ImageFormat.bigTiff])
            foreach (bitDepth; [ubyte(8), ubyte(16)])
            {
                const rowBytes = width * bitDepth / 8;
                const expected = pixels[0 .. rowBytes * height];
                foreach (rowsPerStrip; [0U, height])
                {
                    ImageEncodeOptions options;
                    options.tiff.rowsPerStrip = rowsPerStrip;
                    const request = ImageEncodeRequest(format, width, height, 1, bitDepth,
                        ByteOrder.littleEndian);
                    auto sink = new MemorySink;
                    const result = writeImage(sink, request, expected, rowBytes, options);
                    assert(result.complete && result.bytesWritten == sink.data.length);
                    checkStripFields(sink.data, format == ImageFormat.bigTiff, expected,
                        [expected.length]);

                    const decoded = readImage(sink.data);
                    assert(decoded.complete && decoded.inspection.format == format);
                    assert(decoded.region.info.width == width && decoded.region.info.height == height
                        && decoded.region.info.componentCount == 1);
                    assert(decoded.inspection.tiff.bitsPerSample == bitDepth);
                    assert(decoded.inspection.tiff.rowsPerStrip == height);
                    assert(decoded.cost.path == ImageReadPath.tiffBlocks && decoded.cost.blocksDecoded == 1);
                    assert(decoded.region.data == expected);
                }
            }
    }

    @safe unittest
    {
        import imageio.read : ImageReadPath, ImageWindow, readImage, readImageRegion;
        import transport : MemorySink, MemorySource;

        enum width = 3U, rowsPerStrip = 2U;
        ubyte[width * 6 * 2] pixels;
        foreach (index, ref sample; pixels)
            sample = cast(ubyte)(index * 29 + 11);

        const windows = [
            ImageWindow(1, 1, 2, 2), // First and second strip.
            ImageWindow(1, 3, 2, 2), // Second and final strip.
            ImageWindow(1, 1, 1, 4), // All three strips.
        ];
        const expectedBlocks = [2, 2, 3];

        ImageEncodeOptions options;
        options.tiff.rowsPerStrip = rowsPerStrip;
        foreach (format; [ImageFormat.tiff, ImageFormat.bigTiff])
            foreach (bitDepth; [ubyte(8), ubyte(16)])
            {
                const sampleBytes = bitDepth / 8;
                const rowBytes = width * sampleBytes;
                const fullStripBytes = rowBytes * rowsPerStrip;
                foreach (height; [6U, 5U])
                {
                    // Both images have three strips. The five-row image ends with one row.
                    const lastStripRows = height - 2 * rowsPerStrip;
                    const size_t[3] byteCounts = [fullStripBytes, fullStripBytes,
                        rowBytes * lastStripRows];
                    const expected = pixels[0 .. rowBytes * height];
                    const request = ImageEncodeRequest(format, width, height, 1, bitDepth,
                        ByteOrder.littleEndian);
                    auto sink = new MemorySink;
                    const result = writeImage(sink, request, expected, rowBytes, options);
                    assert(result.complete && result.bytesWritten == sink.data.length);
                    checkStripFields(sink.data, format == ImageFormat.bigTiff, expected, byteCounts[]);

                    const decoded = readImage(sink.data);
                    assert(decoded.complete && decoded.inspection.format == format);
                    assert(decoded.region.info.width == width && decoded.region.info.height == height
                        && decoded.region.info.componentCount == 1);
                    assert(decoded.inspection.tiff.bitsPerSample == bitDepth);
                    assert(decoded.inspection.tiff.rowsPerStrip == rowsPerStrip);
                    assert(decoded.cost.path == ImageReadPath.tiffBlocks
                        && decoded.cost.blocksDecoded == byteCounts.length);
                    assert(decoded.region.data == expected);

                    const lastStrip = readImageRegion(sink.data,
                        ImageWindow(0, 2 * rowsPerStrip, width, lastStripRows));
                    assert(lastStrip.complete && lastStrip.cost.blocksDecoded == 1);
                    assert(lastStrip.region.data == expected[2 * fullStripBytes .. $]);

                    auto source = new MemorySource(sink.data);
                    foreach (index, window; windows)
                    {
                        const roi = readImageRegion(source, window);
                        const windowRowBytes = window.width * sampleBytes;
                        assert(roi.complete && roi.cost.path == ImageReadPath.tiffBlocks);
                        assert(roi.cost.blocksDecoded == expectedBlocks[index]);
                        assert(roi.region.originX == window.x && roi.region.originY == window.y);
                        assert(roi.region.info.width == window.width
                            && roi.region.info.height == window.height);
                        assert(roi.region.info.rowStrideBytes == windowRowBytes);
                        assert(roi.region.data.length == windowRowBytes * window.height);
                        foreach (row; 0 .. window.height)
                        {
                            const inputOffset = (window.y + row) * rowBytes + window.x * sampleBytes;
                            const outputOffset = row * windowRowBytes;
                            assert(roi.region.data[outputOffset .. outputOffset + windowRowBytes]
                                == expected[inputOffset .. inputOffset + windowRowBytes]);
                        }
                    }
                }
            }
    }

    @safe unittest
    {
        import std.file : mkdir, read, remove, rmdir, tempDir, write;
        import std.path : buildPath;
        import std.uuid : randomUUID;
        auto directory = buildPath(tempDir(), "imageio-tiff-" ~ randomUUID().toString());
        mkdir(directory);
        scope (exit) rmdir(directory);
        auto path = buildPath(directory, "output.tif");
        immutable ubyte[] original = [0xaa, 0x55];
        write(path, original);
        scope (exit) remove(path);
        ubyte[4] pixels = [1, 2, 3, 4];

        auto options = ImageWriteOptions.init;
        options.maximumOutputBytes = 1;
        auto failure = writeImageFile(path, ImageWriteRequest(ImageWriteFormat.tiff,
            2, 2, 1, 1, 0, pixels[], 2), options);
        assert(failure.error == ImageWriteError.outputLimitExceeded);
        assert(cast(const(ubyte)[]) read(path) == original);

        auto result = writeClassicTiffFile(path, TiffWriteInfo(2, 2, 1, 1),
            pixels[], 2);
        assert(result.complete);
        auto bytes = cast(const(ubyte)[]) read(path);
        assert(bytes.length > 8 && bytes[0] == 'I' && bytes[1] == 'I');
    }

    @safe unittest
    {
        import transport : MemorySink;
        ubyte[4] pixels = [1, 2, 3, 4];
        auto sink = new MemorySink();
        auto result = writeClassicTiff(sink, TiffWriteInfo(2, 2, 1, 1),
            pixels[], 2);
        assert(result.complete);
        assert(result.bytesWritten == sink.data.length);
        assert(sink.data.length == tiffWriteRequirements(
            TiffWriteInfo(2, 2, 1, 1)).fileBytes);
        assert(sink.data[0 .. 4] == cast(const(ubyte)[])[
            cast(ubyte)'I', cast(ubyte)'I', 42, 0]);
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
        ubyte[1] pixel = [7];
        auto result = writeClassicTiff(new FailingSink(9),
            TiffWriteInfo(1, 1, 1, 1), pixel[], 1);
        assert(result.error == ImageWriteError.sinkFailure);
        assert(result.bytesWritten == 9);
    }

    @safe unittest
    {
        import transport : MemorySink;
        ubyte[1] pixel = [7];
        immutable ushort[4] keys = [1, 1, 0, 0];
        auto sink = new MemorySink();
        auto result = writeClassicTiff(sink, TiffWriteInfo(1, 1, 1, 1),
            pixel[], 1, ImageWriteOptions.init,
            TiffWriteMetadata(cast(const(ubyte)[])"-9999", keys[]));
        assert(result.complete);
        assert(result.metadata == MetadataDisposition.preserved);
        assert(sink.data.canFind(cast(const(ubyte)[])"-9999"));
        assert(sink.data.canFind(cast(const(ubyte)[])[1, 0]));
    }
}
