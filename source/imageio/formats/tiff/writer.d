module imageio.formats.tiff.writer;

import imageio.core.selection : tiffEnabled;

static if (tiffEnabled):

import transport : ByteSink;
import imageio.io : ImageWriteError, ImageWriteResult, ImageWriteOptions;
import imageio.tiff_write : ImageEncodeRequest, ImageEncodeOptions;
import imageio.format : ImageFormat;
import imageio.region : ByteOrder;
import imageio.tiff_big_write : writeBigTiff;
import imageio.tiff_write : TiffWriteInfo, writeClassicTiff;

package(imageio) ImageWriteResult encodeTiff(ByteSink sink, ImageEncodeRequest request,
    scope const(ubyte)[] pixels, size_t rowStride, scope ImageEncodeOptions options,
    ImageWriteOptions codecOptions) @safe
{
    if ((request.bitDepth != 8 && request.bitDepth != 16)
        || (request.bitDepth == 16 && request.byteOrder != ByteOrder.littleEndian))
        return ImageWriteResult(ImageWriteError.unsupportedRepresentation);
    const info = TiffWriteInfo(request.width, request.height, request.components,
        cast(ubyte)(request.bitDepth / 8), options.tiff.rowsPerStrip);
    if (request.format == ImageFormat.tiff)
        return writeClassicTiff(sink, info, pixels, rowStride, codecOptions,
            options.tiff.metadata);
    return writeBigTiff(sink, info, pixels, rowStride, codecOptions, options.tiff.metadata);
}
