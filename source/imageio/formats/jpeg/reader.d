module imageio.formats.jpeg.reader;

import imageio.core.selection : jpegEnabled;

static if (jpegEnabled)
{
    import imageio.format : ImageFormat;
    import imageio.io : ImageReadError;
    import imageio.read : ImageReadLimits, ImageReadOutcome, ImageInspection, ImageWindow,
        ImageReadCost, ImageReadPath, Operation, failed, windowFits, selectWindow;
    import imageio.region : ImageRegion, ImageRegionInfo, PixelLayout, PixelStorage, SampleFormat;

    private alias F = ImageFormat;
    private alias E = ImageReadError;

    import compression.jpeg : JpegLimits = Limits, JpegStatus = Status, MetadataSegment,
        MutablePlane, inspectJpegColorMetadata;
    import imageio.formats.jpeg.native : decodeNativeJpeg, jpegPlaneRepresentation,
        mapJpegColorMetadata;
    import imageio.jpeg_io : mapJpegRead;
    import imageio.region : ImagePlane, Rational;

    package(imageio) ImageReadOutcome readJpegImage(scope const(ubyte)[] encoded, Operation operation,
        ImageWindow window, ImageReadLimits limits) @safe
    {
        const codecLimits = JpegLimits(limits.maximumEncodedBytes, limits.maximumPixels);
        MetadataSegment[255] segments;
        const metadata = inspectJpegColorMetadata(encoded, segments[], codecLimits);
        if (!metadata.ok)
            return failed(mapJpegRead(metadata.status), F.jpeg);
        const frame = metadata.frame;
        auto info = ImageRegionInfo(frame.info.width, frame.info.height, frame.info.components,
            SampleFormat.u8, PixelLayout.planar);
        info.representation = jpegPlaneRepresentation;
        info.colorMetadata = mapJpegColorMetadata(metadata.color);
        info.sourceModel = info.colorMetadata.model;
        auto result = ImageReadOutcome(ImageInspection(E.none, F.jpeg, info));
        if (operation == Operation.inspect)
            return result;
        window = selectWindow(operation, window, info);
        if (!windowFits(window, info.width, info.height))
        {
            result.inspection.error = E.invalidRegion;
            return result;
        }

        size_t maxH, maxV;
        foreach (c; 0 .. frame.info.components)
        {
            if (frame.horizontal[c] > maxH) maxH = frame.horizontal[c];
            if (frame.vertical[c] > maxV) maxV = frame.vertical[c];
        }
        ulong fullBytes, outputBytes;
        foreach (c; 0 .. frame.info.components)
        {
            const h = maxH / frame.horizontal[c];
            const v = maxV / frame.vertical[c];
            if (maxH % frame.horizontal[c] || maxV % frame.vertical[c])
            {
                result.inspection.error = E.unsupportedRepresentation;
                return result;
            }
            const plane = componentWindow(window, h, v);
            fullBytes += cast(ulong)((info.width + h - 1) / h) * ((info.height + v - 1) / v);
            outputBytes += cast(ulong)plane.width * plane.height;
        }
        const crop = (window.width != info.width || window.height != info.height);
        const descriptors = frame.info.components * (ImagePlane.sizeof + MutablePlane.sizeof);
        const scratch = limits.maximumScratchBytes;
        if (outputBytes > limits.maximumOutputBytes || descriptors > scratch
            || (crop && fullBytes > scratch - descriptors))
        {
            result.inspection.error = E.sizeLimit;
            return result;
        }
        JpegStatus status;
        auto decoded = decodeNativeJpeg(encoded, codecLimits, status);
        result.inspection.error = mapJpegRead(status);
        if (!result.complete)
            return result;
        if (crop)
            cropJpeg(decoded, window);
        result.region = decoded;
        result.cost = ImageReadCost(ImageReadPath.fullImageDecode, encoded.length, fullBytes,
            cast(size_t)outputBytes);
        return result;
    }

    private ImageWindow componentWindow(ImageWindow window, size_t h, size_t v)
    @safe pure nothrow @nogc
    {
        const x = window.x / h;
        const y = window.y / v;
        return ImageWindow(x, y, (window.x + window.width + h - 1) / h - x,
            (window.y + window.height + v - 1) / v - y);
    }

    private void cropJpeg(ref ImageRegion region, ImageWindow window) @safe
    {
        foreach (ref plane; region.planes)
        {
            const h = plane.info.geometry.horizontalFactor;
            const v = plane.info.geometry.verticalFactor;
            const requested = componentWindow(window, h, v);
            auto pixels = new ubyte[](requested.width * requested.height);
            foreach (row; 0 .. requested.height)
            {
                const start = (requested.y + row) * plane.rowStrideBytes + requested.x;
                pixels[row * requested.width .. (row + 1) * requested.width] =
                    plane.data[start .. start + requested.width];
            }
            plane.width = requested.width;
            plane.height = requested.height;
            plane.rowStrideBytes = requested.width;
            plane.originX = requested.x;
            plane.originY = requested.y;
            plane.referenceOffsetX = Rational(cast(long)(window.x % h), h);
            plane.referenceOffsetY = Rational(cast(long)(window.y % v), v);
            plane.data = pixels;
        }
        region.originX = window.x;
        region.originY = window.y;
        region.info.width = window.width;
        region.info.height = window.height;
    }
}
