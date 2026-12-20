/** BigTIFF tiled writer using TIFF LZW compression (Compression=5). */
module imageio.tiff_lzw_write;

import imageio.core.selection : tiffEnabled;

static if (tiffEnabled):

import transport : ByteSink;
import imageio.io : ImageWriteError, ImageWriteOptions, ImageWriteResult;
import imageio.tiff_tile_write : TiffTileWriteInfo, writeCompressedBigTiffTiles;

private size_t lzwLiteral(scope const(ubyte)[] input, scope ubyte[] output)
@safe pure nothrow @nogc
{
    size_t p; ulong bits; uint bitCount; size_t literals;
    void put(uint code, uint width) @safe pure nothrow @nogc
    {
        bits = (bits << width) | code; bitCount += width;
        while (bitCount >= 8)
        { bitCount -= 8; output[p++] = cast(ubyte)(bits >> bitCount); bits &= (1UL << bitCount) - 1; }
    }
    put(256, 9);
    foreach (ubyte value; input)
    {
        if (literals == 200) { put(256, 9); literals = 0; }
        put(value, 9); ++literals;
    }
    put(257, 9);
    if (bitCount != 0) output[p++] = cast(ubyte)(bits << (8 - bitCount));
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
        auto r=writeBigTiffLzwTiles(new Sink(7),TiffTileWriteInfo(1,1,1,1,3,1),pixel[],3);
        assert(r.error==ImageWriteError.sinkFailure && r.bytesWritten==7);
    }
}

/** Write chunky UInt8/UInt16 BigTIFF tiles compressed with literal-safe LZW. */
ImageWriteResult writeBigTiffLzwTiles(ByteSink sink, TiffTileWriteInfo info,
    scope const(ubyte)[] source, size_t rowStride,
    ImageWriteOptions options = ImageWriteOptions.init) @safe
{
    if (info.width == 0 || info.height == 0 || info.tileWidth == 0 || info.tileLength == 0
        || info.channels < 1 || info.channels > 4 || (info.sampleBytes != 1 && info.sampleBytes != 2))
        return ImageWriteResult(ImageWriteError.unsupportedRepresentation);
    const pixelBytes = cast(size_t)info.channels * info.sampleBytes, rowBytes = cast(size_t)info.width * pixelBytes;
    if (rowStride < rowBytes || cast(size_t)(info.height - 1) * rowStride + rowBytes > source.length)
        return ImageWriteResult(ImageWriteError.truncatedInput);
    const across = (info.width + info.tileWidth - 1) / info.tileWidth, down = (info.height + info.tileLength - 1) / info.tileLength;
    const tiles = cast(size_t)across * down, rawBytes = cast(size_t)info.tileWidth * info.tileLength * pixelBytes;
    if (rawBytes > (size_t.max - 64) / 2) return ImageWriteResult(ImageWriteError.outputLimitExceeded);
    auto compressed = new ubyte[][](tiles); size_t compressedBytes;
    foreach (size_t n; 0 .. tiles)
    {
        auto raw = new ubyte[](rawBytes); const ty=n/across, tx=n%across;
        foreach (size_t y; 0 .. info.tileLength)
        { const sy=ty*info.tileLength+y; if (sy>=info.height) break; const sx=tx*info.tileWidth;
          const cp=sx+info.tileWidth>info.width?info.width-sx:info.tileWidth;
          raw[y*info.tileWidth*pixelBytes .. y*info.tileWidth*pixelBytes+cp*pixelBytes]=
              source[sy*rowStride+sx*pixelBytes .. sy*rowStride+(sx+cp)*pixelBytes]; }
        auto encoded = new ubyte[](rawBytes * 2 + 64); const produced=lzwLiteral(raw[],encoded[]);
        compressed[n]=encoded[0..produced].dup;
        if (compressedBytes > size_t.max-produced) return ImageWriteResult(ImageWriteError.outputLimitExceeded);
        compressedBytes += produced;
    }
    return writeCompressedBigTiffTiles(sink, info, 5, compressed,
        compressedBytes, options);
}
