/** BigTIFF writer for uncompressed chunky UInt8/UInt16 tiles. */
module imageio.tiff_tile_write;

import imageio.core.selection : tiffEnabled;

static if (tiffEnabled):

import transport : ByteSink;
import imageio.io : ImageWriteError, ImageWriteOptions, ImageWriteResult,
    MetadataDisposition, mapSinkFailure;

struct TiffTileWriteInfo
{
    uint width, height, tileWidth, tileLength;
    ubyte channels, sampleBytes;
}

private void p16(scope ubyte[] b, size_t p, ushort v)
@safe pure nothrow @nogc { b[p] = cast(ubyte)v; b[p + 1] = cast(ubyte)(v >> 8); }
private void p64(scope ubyte[] b, size_t p, ulong v)
@safe pure nothrow @nogc { foreach (size_t i; 0 .. 8) b[p + i] = cast(ubyte)(v >> (i * 8)); }
private void writeEntry(scope ubyte[] b, ref size_t p, ushort tag, ushort type,
    ulong count, ulong value) @safe pure nothrow @nogc
{ p16(b,p,tag); p16(b,p+2,type); p64(b,p+4,count); p64(b,p+12,value); p += 20; }

private struct BigTiffTileLayout
{
    enum entryCount = 11;
    enum offsetsTableOffset = 16 + 8 + entryCount * 20 + 8;

    size_t tileCount;
    size_t byteCountsTableOffset;
    size_t payloadOffset;

    static bool plan(size_t tiles, size_t payloadBytes, size_t limit,
        out BigTiffTileLayout layout) @safe pure nothrow @nogc
    {
        if (tiles == 0 || tiles > (size_t.max - offsetsTableOffset) / (2 * ulong.sizeof))
            return false;
        // A single LONG8 fits directly in the BigTIFF IFD value field.
        const tableBytes = tiles == 1 ? 0 : tiles * ulong.sizeof;
        const payloadOffset = offsetsTableOffset + 2 * tableBytes;
        if (payloadOffset > limit || payloadBytes > limit - payloadOffset)
            return false;
        layout = BigTiffTileLayout(tiles, offsetsTableOffset + tableBytes, payloadOffset);
        return true;
    }

    void writeDirectory(scope ubyte[] buf, TiffTileWriteInfo info,
        ushort compression, size_t firstByteCount) const @safe pure nothrow @nogc
    {
        buf[0] = 'I'; buf[1] = 'I';
        p16(buf, 2, 43); p16(buf, 4, 8); p16(buf, 6, 0);
        p64(buf, 8, 16); p64(buf, 16, entryCount);
        size_t p = 24;
        ulong bitsValue;
        foreach (size_t channel; 0 .. info.channels)
            bitsValue |= cast(ulong)(info.sampleBytes * 8) << (channel * 16);
        writeEntry(buf, p, 256, 16, 1, info.width);
        writeEntry(buf, p, 257, 16, 1, info.height);
        writeEntry(buf, p, 258, 3, info.channels, bitsValue);
        writeEntry(buf, p, 259, 3, 1, compression);
        writeEntry(buf, p, 262, 3, 1, info.channels <= 2 ? 1 : 2);
        writeEntry(buf, p, 277, 3, 1, info.channels);
        writeEntry(buf, p, 284, 3, 1, 1);
        writeEntry(buf, p, 322, 16, 1, info.tileWidth);
        writeEntry(buf, p, 323, 16, 1, info.tileLength);
        writeEntry(buf, p, 324, 16, tileCount, tileCount == 1 ? payloadOffset : offsetsTableOffset);
        writeEntry(buf, p, 325, 16, tileCount, tileCount == 1 ? firstByteCount : byteCountsTableOffset);
        p64(buf, p, 0);
    }

    void writeTableEntry(scope ubyte[] buf, size_t index, size_t offset,
        size_t byteCount) const @safe pure nothrow @nogc
    {
        if (tileCount > 1)
        {
            p64(buf, offsetsTableOffset + index * ulong.sizeof, offset);
            p64(buf, byteCountsTableOffset + index * ulong.sizeof, byteCount);
        }
    }
}

private ImageWriteResult writeTileBuffer(ByteSink sink, scope const(ubyte)[] buf) @safe
{
    auto written = sink.write(buf);
    if (written.hasError)
        return mapSinkFailure(written.error().bytesWritten, written.error().kind);
    if (written.value().bytesWritten != buf.length)
        return ImageWriteResult(ImageWriteError.sinkFailure, written.value().bytesWritten);
    return ImageWriteResult(ImageWriteError.none, buf.length, MetadataDisposition.notApplicable);
}

package ImageWriteResult writeCompressedBigTiffTiles(ByteSink sink, TiffTileWriteInfo info,
    ushort compression, scope const(ubyte[])[] tiles, size_t compressedBytes,
    ImageWriteOptions options) @safe
{
    BigTiffTileLayout layout;
    if (!BigTiffTileLayout.plan(tiles.length, compressedBytes, options.maximumOutputBytes, layout))
        return ImageWriteResult(ImageWriteError.outputLimitExceeded);

    auto buf = new ubyte[](layout.payloadOffset + compressedBytes);
    layout.writeDirectory(buf, info, compression, tiles[0].length);
    size_t offset = layout.payloadOffset;
    foreach (index, tile; tiles)
    {
        layout.writeTableEntry(buf, index, offset, tile.length);
        buf[offset .. offset + tile.length] = tile;
        offset += tile.length;
    }
    return writeTileBuffer(sink, buf);
}

ImageWriteResult writeBigTiffTiles(ByteSink sink, TiffTileWriteInfo info,
    scope const(ubyte)[] source, size_t rowStride,
    ImageWriteOptions options = ImageWriteOptions.init) @safe
{
    if (info.width == 0 || info.height == 0 || info.tileWidth == 0
        || info.tileLength == 0 || info.channels < 1 || info.channels > 4
        || (info.sampleBytes != 1 && info.sampleBytes != 2))
        return ImageWriteResult(ImageWriteError.unsupportedRepresentation);
    const pixelBytes = cast(size_t)info.channels * info.sampleBytes;
    const rowBytes = cast(size_t)info.width * pixelBytes;
    if (rowStride < rowBytes || cast(size_t)(info.height - 1) * rowStride
        + rowBytes > source.length)
        return ImageWriteResult(ImageWriteError.truncatedInput);
    const across = (info.width + info.tileWidth - 1) / info.tileWidth;
    const down = (info.height + info.tileLength - 1) / info.tileLength;
    const tiles = cast(size_t)across * down;
    const tileBytes = cast(size_t)info.tileWidth * info.tileLength * pixelBytes;
    BigTiffTileLayout layout;
    if (tiles == 0 || tileBytes > size_t.max / tiles
        || !BigTiffTileLayout.plan(tiles, tileBytes * tiles, options.maximumOutputBytes, layout))
        return ImageWriteResult(ImageWriteError.outputLimitExceeded);
    auto buf = new ubyte[](layout.payloadOffset + tileBytes * tiles);
    layout.writeDirectory(buf, info, 1, tileBytes);
    foreach (size_t ty; 0 .. down) foreach (size_t tx; 0 .. across)
    {
        const n = ty * across + tx;
        const off = layout.payloadOffset + n * tileBytes;
        layout.writeTableEntry(buf, n, off, tileBytes);
        foreach (size_t y; 0 .. info.tileLength)
        {
            const sy = ty * info.tileLength + y;
            if (sy >= info.height) break;
            const sx = tx * info.tileWidth;
            const copyPixels = (sx + info.tileWidth > info.width)
                ? info.width - sx : info.tileWidth;
            buf[off + y * info.tileWidth * pixelBytes
                .. off + y * info.tileWidth * pixelBytes + copyPixels * pixelBytes] =
                source[sy * rowStride + sx * pixelBytes
                    .. sy * rowStride + (sx + copyPixels) * pixelBytes];
        }
    }
    return writeTileBuffer(sink, buf);
}

version (unittest)
{
    import transport : ByteSource;
    import imageio.tiff_deflate_write : writeBigTiffDeflateTiles;
    import imageio.tiff_lzw_write : writeBigTiffLzwTiles;
    import imageio.tiff_packbits_write : writeBigTiffPackBitsTiles;

    private enum losslessTileWriters = [&writeBigTiffTiles, &writeBigTiffDeflateTiles,
        &writeBigTiffLzwTiles, &writeBigTiffPackBitsTiles];

    // The rightmost tile column is three pixels wide and the bottom tile row is five pixels high.
    private enum uint windowImageWidth = 35, windowImageHeight = 37, windowTileSize = 16;

    private void checkTileWindows(ByteSource source, scope const(ubyte)[] expected,
        TiffTileWriteInfo info) @safe
    {
        import imageio.format : ImageFormat;
        import imageio.read : ImageReadPath, ImageWindow, readImageRegion;

        const windows = [
            ImageWindow(14, 3, 5, 4),  // Two full tile columns.
            ImageWindow(3, 14, 4, 5),  // Two full tile rows.
            ImageWindow(30, 7, 5, 3),  // Right edge.
            ImageWindow(9, 30, 4, 7),  // Bottom edge.
            ImageWindow(30, 29, 5, 8), // Right and bottom edges.
        ];
        const expectedBlocks = [2, 2, 2, 2, 4];
        const pixelBytes = info.channels * info.sampleBytes;
        const rowBytes = info.width * pixelBytes;

        foreach (index, window; windows)
        {
            const roi = readImageRegion(source, window);
            assert(roi.complete && roi.inspection.format == ImageFormat.bigTiff);
            assert(roi.inspection.tiff.tileCount == 9
                && roi.inspection.tiff.bitsPerSample == info.sampleBytes * 8);
            assert(roi.cost.path == ImageReadPath.tiffBlocks
                && roi.cost.blocksDecoded == expectedBlocks[index]);
            assert(roi.region.originX == window.x && roi.region.originY == window.y);
            assert(roi.region.info.width == window.width && roi.region.info.height == window.height
                && roi.region.info.componentCount == info.channels);

            const windowRowBytes = window.width * pixelBytes;
            assert(roi.region.info.rowStrideBytes == windowRowBytes);
            assert(roi.region.data.length == windowRowBytes * window.height);
            foreach (row; 0 .. window.height)
            {
                const inputOffset = (window.y + row) * rowBytes + window.x * pixelBytes;
                const outputOffset = row * windowRowBytes;
                assert(roi.region.data[outputOffset .. outputOffset + windowRowBytes]
                    == expected[inputOffset .. inputOffset + windowRowBytes]);
            }
        }
    }
}

@safe unittest
{
    import imageio.format : ImageFormat;
    import imageio.read : readImage;
    import transport : MemorySink;

    enum height = 11;
    enum tileSize = 16;
    enum channels = 3;
    const compressions = [1, 8, 5, 32773];

    foreach (width; [13U, 19U])
    {
        const tileCount = width <= tileSize ? 1 : 2;
        foreach (sampleBytes; [cast(ubyte) 1, cast(ubyte) 2])
        {
            const rowBytes = width * channels * sampleBytes;
            auto pixels = new ubyte[](rowBytes * height);
            foreach (index, ref value; pixels)
                value = cast(ubyte)(index * 13 + index / rowBytes);
            const info = TiffTileWriteInfo(width, height, tileSize, tileSize, channels, sampleBytes);

            foreach (index, writer; losslessTileWriters)
            {
                auto sink = new MemorySink;
                const written = writer(sink, info, pixels, rowBytes, ImageWriteOptions.init);
                assert(written.complete && written.bytesWritten == sink.data.length);
                auto decoded = readImage(sink.data);
                assert(decoded.complete && decoded.inspection.format == ImageFormat.bigTiff);
                assert(decoded.inspection.tiff.compression == compressions[index]);
                assert(decoded.inspection.tiff.tileCount == tileCount);
                assert(decoded.cost.blocksDecoded == tileCount);
                assert(decoded.region.data == pixels);

                ImageWriteOptions limited;
                limited.maximumOutputBytes = written.bytesWritten - 1;
                auto limitedSink = new MemorySink;
                const rejected = writer(limitedSink, info, pixels, rowBytes, limited);
                assert(rejected.error == ImageWriteError.outputLimitExceeded);
                assert(limitedSink.data.length == 0);
            }
        }
    }
}

@safe unittest
{
    import transport : MemorySink, MemorySource;

    enum channels = 3;
    foreach (sampleBytes; [ubyte(1), ubyte(2)])
    {
        const rowBytes = windowImageWidth * channels * sampleBytes;
        auto pixels = new ubyte[](rowBytes * windowImageHeight);
        foreach (index, ref value; pixels)
            value = cast(ubyte)(index * 13 + index / rowBytes);
        const info = TiffTileWriteInfo(windowImageWidth, windowImageHeight, windowTileSize,
            windowTileSize, channels, sampleBytes);

        foreach (writer; losslessTileWriters)
        {
            auto sink = new MemorySink;
            const written = writer(sink, info, pixels, rowBytes, ImageWriteOptions.init);
            assert(written.complete);
            checkTileWindows(new MemorySource(sink.data), pixels, info);
        }
    }
}

version (unittest)
{
    import imageio.core.selection : jpegEnabled;

    static if (jpegEnabled)
    @safe unittest
    {
        import imageio.format : ImageFormat;
        import imageio.read : readImage;
        import imageio.tiff_jpeg_write : writeBigTiffJpegTiles;
        import transport : MemorySink, MemorySource;

        foreach (channels; [ubyte(1), ubyte(3)])
        {
            const rowBytes = windowImageWidth * channels;
            auto pixels = new ubyte[](rowBytes * windowImageHeight);
            foreach (y; 0 .. windowImageHeight)
                foreach (x; 0 .. windowImageWidth)
                    foreach (channel; 0 .. channels)
                        pixels[y * rowBytes + x * channels + channel] =
                            cast(ubyte)(48 + x + y + channel * (24 + x / 4 + y / 8));
            const info = TiffTileWriteInfo(windowImageWidth, windowImageHeight, windowTileSize,
                windowTileSize, channels, 1);
            auto sink = new MemorySink;
            assert(writeBigTiffJpegTiles(sink, info, pixels, rowBytes).complete);

            // Use the whole-image decode as the reference for lossy native samples.
            const decoded = readImage(sink.data);
            assert(decoded.complete && decoded.inspection.format == ImageFormat.bigTiff);
            assert(decoded.inspection.tiff.compression == 7 && decoded.cost.blocksDecoded == 9);
            assert(decoded.region.info.componentCount == channels
                && decoded.region.data.length == pixels.length);
            checkTileWindows(new MemorySource(sink.data), decoded.region.data, info);
        }
    }
}
