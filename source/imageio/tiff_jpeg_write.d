/** BigTIFF tiled writer using baseline JPEG tiles (Compression=7). */
module imageio.tiff_jpeg_write;

import imageio.core.selection : tiffEnabled, jpegEnabled;

static if (tiffEnabled && jpegEnabled):

import transport : ByteSink, MemorySink;
import imageio.io : ImageWriteError, ImageWriteOptions, ImageWriteResult;
import imageio.jpeg_io : JpegWriteInfo, writeJpeg;
import imageio.tiff_tile_write : TiffTileWriteInfo, writeCompressedBigTiffTiles;

/** Write chunky UInt8 BigTIFF tiles as independent baseline 4:4:4 JPEGs.
 * JPEG is lossy by definition; no colour or range conversion is implied.
 */
ImageWriteResult writeBigTiffJpegTiles(ByteSink sink, TiffTileWriteInfo info,
    scope const(ubyte)[] source, size_t rowStride,
    ImageWriteOptions options = ImageWriteOptions.init) @safe
{
    if(info.width==0||info.height==0||info.tileWidth==0||info.tileLength==0||info.sampleBytes!=1
        ||(info.channels!=1&&info.channels!=3))return ImageWriteResult(ImageWriteError.unsupportedRepresentation);
    const pixelBytes=cast(size_t)info.channels, rowBytes=cast(size_t)info.width*pixelBytes;
    if(rowStride<rowBytes||cast(size_t)(info.height-1)*rowStride+rowBytes>source.length)return ImageWriteResult(ImageWriteError.truncatedInput);
    const across=(info.width+info.tileWidth-1)/info.tileWidth, down=(info.height+info.tileLength-1)/info.tileLength;
    const tiles=cast(size_t)across*down, rawBytes=cast(size_t)info.tileWidth*info.tileLength*pixelBytes;
    auto compressed=new const(ubyte)[][](tiles); size_t compressedBytes;
    foreach(size_t n;0..tiles){auto raw=new ubyte[](rawBytes);const ty=n/across,tx=n%across;
        foreach(size_t y;0..info.tileLength){const sy=ty*info.tileLength+y;if(sy>=info.height)break;const sx=tx*info.tileWidth;const cp=sx+info.tileWidth>info.width?info.width-sx:info.tileWidth;
            raw[y*info.tileWidth*pixelBytes..y*info.tileWidth*pixelBytes+cp*pixelBytes]=source[sy*rowStride+sx*pixelBytes..sy*rowStride+(sx+cp)*pixelBytes];}
        auto tile = new MemorySink;
        const result = writeJpeg(tile, JpegWriteInfo(info.tileWidth, info.tileLength, info.channels),
            raw[], info.tileWidth * pixelBytes);
        if (!result.complete)
            return result.error == ImageWriteError.outputLimitExceeded ? result :
                ImageWriteResult(ImageWriteError.sourceFailure);
        if (compressedBytes > size_t.max - result.bytesWritten)
            return ImageWriteResult(ImageWriteError.outputLimitExceeded);
        compressed[n] = tile.data;
        compressedBytes += result.bytesWritten;
    }
    return writeCompressedBigTiffTiles(sink, info, 7, compressed,
        compressedBytes, options);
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
        auto r=writeBigTiffJpegTiles(new Sink(7),TiffTileWriteInfo(1,1,1,1,3,1),pixel[],3);
        assert(r.error==ImageWriteError.sinkFailure && r.bytesWritten==7);
    }
}
