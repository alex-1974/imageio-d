module imageio.formats.jpeg.writer;

import imageio.core.selection : jpegEnabled;

static if (jpegEnabled):

import transport : ByteSink;
import imageio.io : ImageWriteError, ImageWriteResult, ImageWriteOptions;
import imageio.tiff_write : ImageEncodeRequest, ImageEncodeOptions;
import imageio.region : SourceModel;
import imageio.jpeg_io : JpegWriteInfo, writeBaselineJpeg;

package(imageio) ImageWriteResult encodeJpeg(ByteSink sink, ImageEncodeRequest request,
    scope const(ubyte)[] pixels, size_t rowStride, scope ImageEncodeOptions options,
    ImageWriteOptions codecOptions) @safe
{
    if (request.bitDepth != 8
        || (request.components == 3 && request.model != SourceModel.rgb))
        return ImageWriteResult(ImageWriteError.unsupportedRepresentation);
    return writeBaselineJpeg(sink, JpegWriteInfo(request.width, request.height,
        request.components), pixels, rowStride, options.jpeg.quality,
        options.jpeg.sampling, options.jpeg.restartInterval, codecOptions,
        options.jpeg.metadata);
}
