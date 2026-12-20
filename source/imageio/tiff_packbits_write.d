/** BigTIFF tiled writer using TIFF PackBits compression (Compression=32773). */
module imageio.tiff_packbits_write;

import imageio.core.selection : tiffEnabled;

static if (tiffEnabled):

import transport : ByteSink;
import imageio.io : ImageWriteError, ImageWriteOptions, ImageWriteResult;
import imageio.tiff_tile_write : TiffTileWriteInfo, writeCompressedBigTiffTiles;

private size_t packBits(scope const(ubyte)[] input, scope ubyte[] output)
@safe pure nothrow @nogc
{
    size_t i, p;
    while (i < input.length)
    {
        size_t run = 1;
        while (i + run < input.length && run < 128 && input[i + run] == input[i]) ++run;
        if (run >= 3) { output[p++] = cast(ubyte)(1 - run); output[p++] = input[i]; i += run; continue; }
        const start = i; i += run;
        while (i < input.length && i - start < 128)
        {
            size_t next = 1;
            while (i + next < input.length && next < 128 && input[i + next] == input[i]) ++next;
            if (next >= 3) break;
            i += next;
        }
        const count = i - start; output[p++] = cast(ubyte)(count - 1);
        output[p .. p + count] = input[start .. i]; p += count;
    }
    return p;
}

version (unittest)
{
    @safe unittest
    {
        import transport : ByteSink, WriteError, WriteFailure, WriteLimits, WriteResult;
        class Sink : ByteSink { size_t n; this(size_t n){this.n=n;}
            WriteResult write(scope const(ubyte)[] b, WriteLimits l=WriteLimits.init)
            { return WriteResult.failure(WriteFailure(WriteError.destinationFailure,n<b.length?n:b.length)); } }
        ubyte[3] pixel=[1,2,3];
        auto r=writeBigTiffPackBitsTiles(new Sink(7),TiffTileWriteInfo(1,1,1,1,3,1),pixel[],3);
        assert(r.error==ImageWriteError.sinkFailure && r.bytesWritten==7);
    }
}

/** Write chunky UInt8/UInt16 BigTIFF tiles compressed with PackBits. */
ImageWriteResult writeBigTiffPackBitsTiles(ByteSink sink, TiffTileWriteInfo info,
    scope const(ubyte)[] source, size_t rowStride,
    ImageWriteOptions options = ImageWriteOptions.init) @safe
{
    if (info.width == 0 || info.height == 0 || info.tileWidth == 0 || info.tileLength == 0
        || info.channels < 1 || info.channels > 4 || (info.sampleBytes != 1 && info.sampleBytes != 2))
        return ImageWriteResult(ImageWriteError.unsupportedRepresentation);
    const pixelBytes = cast(size_t)info.channels * info.sampleBytes;
    const rowBytes = cast(size_t)info.width * pixelBytes;
    if (rowStride < rowBytes || cast(size_t)(info.height - 1) * rowStride + rowBytes > source.length)
        return ImageWriteResult(ImageWriteError.truncatedInput);
    const across = (info.width + info.tileWidth - 1) / info.tileWidth;
    const down = (info.height + info.tileLength - 1) / info.tileLength;
    const tiles = cast(size_t)across * down;
    const rawBytes = cast(size_t)info.tileWidth * info.tileLength * pixelBytes;
    if (rawBytes > (size_t.max - 2) / 2) return ImageWriteResult(ImageWriteError.outputLimitExceeded);
    auto compressed = new ubyte[][](tiles); size_t compressedBytes;
    foreach (size_t n; 0 .. tiles)
    {
        auto raw = new ubyte[](rawBytes);
        const ty = n / across, tx = n % across;
        foreach (size_t y; 0 .. info.tileLength)
        {
            const sy = ty * info.tileLength + y; if (sy >= info.height) break;
            const sx = tx * info.tileWidth;
            const copyPixels = sx + info.tileWidth > info.width ? info.width - sx : info.tileWidth;
            raw[y * info.tileWidth * pixelBytes .. y * info.tileWidth * pixelBytes + copyPixels * pixelBytes] =
                source[sy * rowStride + sx * pixelBytes .. sy * rowStride + (sx + copyPixels) * pixelBytes];
        }
        auto encoded = new ubyte[](rawBytes * 2 + 2);
        size_t produced;
        const encodedRowBytes = cast(size_t)info.tileWidth * pixelBytes;
        foreach (size_t y; 0 .. info.tileLength)
            produced += packBits(raw[y * encodedRowBytes .. (y + 1) * encodedRowBytes],
                encoded[produced .. $]);
        compressed[n] = encoded[0 .. produced].dup;
        if (compressedBytes > size_t.max - produced) return ImageWriteResult(ImageWriteError.outputLimitExceeded);
        compressedBytes += produced;
    }
    return writeCompressedBigTiffTiles(sink, info, 32773, compressed,
        compressedBytes, options);
}
