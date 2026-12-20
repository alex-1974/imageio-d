module imageio.formats.png.writer;

import imageio.core.selection : pngEnabled;

static if (pngEnabled):

import transport : ByteSink;
import imageio.io : ImageWriteError, ImageWriteResult, ImageWriteOptions, MetadataDisposition;
import imageio.tiff_write : ImageEncodeRequest, ImageEncodeOptions;
import imageio.region : ByteOrder;
import imageio.png_write : PngWriteInfo, writePng;
import imageio.tiff_write : PngColorType;

package(imageio) ImageWriteResult encodePng(ByteSink sink, ImageEncodeRequest request,
    scope const(ubyte)[] pixels, size_t rowStride, scope ImageEncodeOptions options,
    ImageWriteOptions codecOptions) @safe
{
    if (request.bitDepth == 16 && request.byteOrder != ByteOrder.bigEndian)
        return ImageWriteResult(ImageWriteError.unsupportedRepresentation);
    const type = cast(ubyte)options.png.colorType;
    const componentCounts = [1, 0, 3, 1, 2, 0, 4];
    if (type >= componentCounts.length || request.components != componentCounts[type])
        return ImageWriteResult(ImageWriteError.unsupportedRepresentation);
    const info = PngWriteInfo(request.width, request.height, request.bitDepth, type,
        false, options.png.palette, options.png.textKeyword, options.png.textValue);
    auto png = writePng(sink, info, pixels, rowStride, codecOptions);
    if (png.complete && type == PngColorType.palette)
        png.metadata = MetadataDisposition.preserved;
    return png;
}
