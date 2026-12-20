module imageio.formats.jpeg.native;

import imageio.core.selection : jpegEnabled;

static if (jpegEnabled)
{
    import compression.jpeg : decodeJpegPlanes, inspectJpegFrame, encodeJpeg, Info, EncodeOptions,
        Sampling, MutablePlane, Limits, ComponentSignal, PixelRegion, RestartIndexEntry,
        buildJpegRestartIndex, planJpegPlanesRegion, decodeJpegPlanesRegion,
        decodeJpegPlanesRegionIndexed, inspectJpegColorMetadata, MetadataSegment, JpegColorMetadata,
        CompressionByteOrder = ByteOrder, JpegStatus = Status;
    import imageio.region : ImageRegion, ImageRegionInfo, ImagePlane, ImagePlaneInfo,
        PixelLayout, SampleFormat, ComponentRole, SourceModel, MetadataState, SampleSignedness,
        SourceColorMetadata, ColorMatrix, ColorRange, TransferFunction, ColorPrimaries,
        ByteOrder, Rational, unknownPhaseSampling, sampleCenter, ImageRepresentation,
        SampleRepresentation, SampleNumericType, SamplePacking, PixelStorage, AlphaInfo;
    import imageio.tiff : TiffDecodeError, TiffDecodeResult;
    version (unittest) import imageio.tiff : decodeJpegPlanes, decodeJpegRegion;

    package(imageio) SourceColorMetadata mapJpegColorMetadata(
        JpegColorMetadata source) @safe pure nothrow @nogc
    {
        SourceColorMetadata result;
        result.state = cast(MetadataState) source.state;
        result.model = cast(SourceModel) source.model;
        result.modelState = cast(MetadataState) source.modelState;
        result.matrix = cast(ColorMatrix) source.matrix;
        result.matrixState = cast(MetadataState) source.matrixState;
        result.range = cast(ColorRange) source.range;
        result.rangeState = cast(MetadataState) source.rangeState;
        result.transfer = cast(TransferFunction) source.transfer;
        result.transferState = cast(MetadataState) source.transferState;
        result.primaries = cast(ColorPrimaries) source.primaries;
        result.primariesState = cast(MetadataState) source.primariesState;
        result.bitDepth = source.bitDepth;
        result.bitDepthState = cast(MetadataState) source.bitDepthState;
        result.signedness = cast(SampleSignedness) source.signedness;
        result.byteOrder = source.byteOrder == CompressionByteOrder.notApplicable
            ? ByteOrder.unknown : cast(ByteOrder) source.byteOrder;
        return result;
    }

    package(imageio) immutable ImageRepresentation jpegPlaneRepresentation = ImageRepresentation(
        SampleRepresentation(SampleNumericType.unsignedInteger, 8, SamplePacking.byteAligned,
            ByteOrder.notApplicable, MetadataState.known), MetadataState.absent,
        MetadataState.absent, AlphaInfo(MetadataState.absent));

    package(imageio) ImageRegion decodeNativeJpeg(scope const(ubyte)[] encoded, Limits limits,
        out JpegStatus status) @safe
    {
        auto frame = inspectJpegFrame(encoded, limits);
        status = frame.status;
        if (!frame.ok)
            return ImageRegion.init;
        MetadataSegment[255] metadataSegments;
        auto colorMetadata = inspectJpegColorMetadata(encoded, metadataSegments[], limits);
        status = colorMetadata.status;
        if (!colorMetadata.ok)
            return ImageRegion.init;
        auto width = cast(size_t) frame.info.width;
        auto height = cast(size_t) frame.info.height;
        auto maxH = frame.horizontal[0];
        auto maxV = frame.vertical[0];
        foreach (c; 1 .. frame.info.components)
        {
            if (frame.horizontal[c] > maxH) maxH = frame.horizontal[c];
            if (frame.vertical[c] > maxV) maxV = frame.vertical[c];
        }
        ImagePlane[] planes = new ImagePlane[](frame.info.components);
        MutablePlane[] destinations = new MutablePlane[](frame.info.components);
        foreach (c; 0 .. frame.info.components)
        {
            auto planeWidth = (width * frame.horizontal[c] + maxH - 1) / maxH;
            auto planeHeight = (height * frame.vertical[c] + maxV - 1) / maxV;
            auto bytes = new ubyte[](planeWidth * planeHeight);
            auto role = ComponentRole.generic;
            if (frame.signal == ComponentSignal.jfifYCbCr
                || frame.signal == ComponentSignal.adobeYCbCr)
                role = c == 0 ? ComponentRole.luma
                    : c == 1 ? ComponentRole.chromaBlue : ComponentRole.chromaRed;
            auto planeInfo = ImagePlaneInfo(frame.ids[c], frame.horizontal[c],
                frame.vertical[c],
                unknownPhaseSampling(maxH / frame.horizontal[c],
                    maxV / frame.vertical[c]), role);
            planeInfo.samples = jpegPlaneRepresentation.samples;
            planes[c] = ImagePlane(planeInfo, planeWidth, planeHeight, 0, 0,
                planeWidth, bytes, Rational.init, Rational.init, PixelStorage.owned);
            destinations[c] = MutablePlane(planes[c].data, planeWidth);
        }
        auto decoded = decodeJpegPlanes(encoded, destinations[], limits);
        status = decoded.status;
        if (!decoded.ok)
            return ImageRegion.init;
        auto info = ImageRegionInfo(width, height, frame.info.components,
            SampleFormat.u8, PixelLayout.planar, 0, 0, 0,
            frame.signal == ComponentSignal.jfifYCbCr
                || frame.signal == ComponentSignal.adobeYCbCr
                ? SourceModel.yCbCr
                : frame.signal == ComponentSignal.adobeRGB ? SourceModel.rgb
                : frame.signal == ComponentSignal.gray ? SourceModel.gray
                : SourceModel.unknown);
        info.colorMetadata = mapJpegColorMetadata(colorMetadata.color);
        info.sourceModel = info.colorMetadata.model;
        info.representation = jpegPlaneRepresentation;
        return ImageRegion(info, 0, 0, null, planes, PixelStorage.owned);
    }

    /** Decode a JPEG ROI through the bounded fallback path.

        The current baseline codec decodes complete component planes, then crops
        the requested reference-grid window. `region.originX/Y` identify the
        requested source window and each plane origin identifies the corresponding
        source-plane coordinate. This is intentionally observable full-decode
        behaviour; native MCU skipping is a later JPEG gate qualification.
     */
    package(imageio) TiffDecodeResult decodeNativeJpegRegion(scope const(ubyte)[] encoded,
        size_t x, size_t y, size_t width, size_t height)
    @safe
    {
        auto frame = inspectJpegFrame(encoded[]);
        if (!frame.ok)
            return TiffDecodeResult(TiffDecodeError.truncated);
        MetadataSegment[255] metadataSegments;
        auto colorMetadata = inspectJpegColorMetadata(encoded[], metadataSegments[]);
        if (!colorMetadata.ok)
            return TiffDecodeResult(TiffDecodeError.truncated);
        auto plan = planJpegPlanesRegion(frame,
            PixelRegion(x, y, width, height));
        if (!plan.ok)
            return TiffDecodeResult(TiffDecodeError.invalidRegion);

        ImagePlane[] planes = new ImagePlane[](frame.info.components);
        MutablePlane[] destinations = new MutablePlane[](frame.info.components);
        foreach (c; 0 .. frame.info.components)
        {
            auto maxH = frame.horizontal[0];
            auto maxV = frame.vertical[0];
            // Convert the component's sampling factor to its spacing in the
            // reference grid.  The luma component is normally maxH/maxV and thus
            // has spacing one; a 1x1 chroma component in a 4:2:0 frame has spacing
            // two.  Keeping this as an integer ratio preserves odd-crop phase.
            const h = maxH / frame.horizontal[c];
            const v = maxV / frame.vertical[c];
            const planeX = x / h;
            const planeY = y / v;
            const planeWidth = (width + h - 1) / h;
            const planeHeight = (height + v - 1) / v;
            auto bytes = new ubyte[](planeWidth * planeHeight);
            auto role = ComponentRole.generic;
            if (frame.signal == ComponentSignal.jfifYCbCr
                || frame.signal == ComponentSignal.adobeYCbCr)
                role = c == 0 ? ComponentRole.luma
                    : c == 1 ? ComponentRole.chromaBlue : ComponentRole.chromaRed;
            auto info = ImagePlaneInfo(frame.ids[c], frame.horizontal[c],
                frame.vertical[c], unknownPhaseSampling(
                    maxH / frame.horizontal[c], maxV / frame.vertical[c]), role);
            info.samples = jpegPlaneRepresentation.samples;
            planes[c] = ImagePlane(info, planeWidth, planeHeight,
                planeX, planeY, planeWidth, bytes,
                Rational(cast(long)(x % h), h),
                Rational(cast(long)(y % v), v), PixelStorage.owned);
            destinations[c] = MutablePlane(bytes, planeWidth);
        }

        const pixelCount = cast(ulong) frame.info.width * frame.info.height;
        const mcuCount = ((frame.info.width + frame.horizontal[0] * 8 - 1)
            / (frame.horizontal[0] * 8))
            * ((frame.info.height + frame.vertical[0] * 8 - 1)
            / (frame.vertical[0] * 8));
        RestartIndexEntry[] entries = new RestartIndexEntry[](cast(size_t)mcuCount);
        auto index = buildJpegRestartIndex(encoded[], entries[]);
        auto decoded = index.ok && index.entries != 0
            ? decodeJpegPlanesRegionIndexed(encoded[], PixelRegion(x, y, width, height),
                destinations[], index, entries[], null)
            : decodeJpegPlanesRegion(encoded[], PixelRegion(x, y, width, height),
                destinations[], null);
        if (!decoded.ok)
            return TiffDecodeResult(TiffDecodeError.truncated);

        auto model = frame.signal == ComponentSignal.jfifYCbCr
            || frame.signal == ComponentSignal.adobeYCbCr ? SourceModel.yCbCr
            : frame.signal == ComponentSignal.adobeRGB ? SourceModel.rgb
            : frame.signal == ComponentSignal.gray ? SourceModel.gray
            : SourceModel.unknown;
        auto regionInfo = ImageRegionInfo(width, height, frame.info.components,
            SampleFormat.u8, PixelLayout.planar, 0, 0, 0, model);
        regionInfo.colorMetadata = mapJpegColorMetadata(colorMetadata.color);
        regionInfo.sourceModel = regionInfo.colorMetadata.model;
        regionInfo.representation = jpegPlaneRepresentation;
        return TiffDecodeResult(TiffDecodeError.none,
            ImageRegion(regionInfo, x, y, null, planes, PixelStorage.owned));
    }

    unittest
    {
        // Decoder-level metadata receipt for odd dimensions and both subsampling
        // layouts. The padded source stride also proves that the fixture is not
        // relying on tightly packed RGB rows.
        import imageio.region : ComponentRole, SourceModel;

        const width = 5, height = 3, stride = width * 3 + 2;
        auto rgb = new ubyte[](stride * height);
        foreach (y; 0 .. height)
            foreach (x; 0 .. width)
            {
                auto p = y * stride + x * 3;
                rgb[p .. p + 3] = [cast(ubyte)(x * 20), cast(ubyte)(y * 30), 90];
            }

        foreach (sampling; [Sampling.s420, Sampling.s422])
        {
            auto encoded = new ubyte[](64 * 1024);
            auto written = encodeJpeg(Info(cast(uint)width, cast(uint)height, 3),
                rgb, stride, encoded, EncodeOptions(75, sampling, 1));
            assert(written.ok);

            auto decoded = decodeJpegPlanes(encoded[0 .. written.written]);
            assert(decoded.ok);
            assert(decoded.region.info.sourceModel == SourceModel.yCbCr);
            assert(decoded.region.info.colorMetadata.state == MetadataState.known);
            assert(decoded.region.info.colorMetadata.modelState == MetadataState.known);
            assert(decoded.region.info.colorMetadata.bitDepth == 8);
            assert(decoded.region.info.colorMetadata.bitDepthState == MetadataState.known);
            assert(decoded.region.info.colorMetadata.rangeState == MetadataState.absent);
            assert(decoded.region.info.colorMetadata.transferState == MetadataState.absent);
            assert(decoded.region.info.colorMetadata.primariesState == MetadataState.absent);
            assert(decoded.region.planes.length == 3);
            assert(decoded.region.planes[0].info.role == ComponentRole.luma);
            assert(decoded.region.planes[1].info.role == ComponentRole.chromaBlue);
            assert(decoded.region.planes[2].info.role == ComponentRole.chromaRed);

            const expectedHeight = sampling == Sampling.s420 ? 2 : 3;
            assert(decoded.region.planes[1].info.horizontalSampling == 1);
            assert(decoded.region.planes[1].info.verticalSampling == 1);
            assert(decoded.region.planes[1].width == (width + 1) / 2);
            assert(decoded.region.planes[1].height == expectedHeight);
            assert(!decoded.region.planes[1].info.geometry.valid);
            assert(decoded.region.planes[1].info.geometry.horizontalFactor == 2);
            assert(decoded.region.planes[1].info.geometry.verticalFactor
                == (sampling == Sampling.s420 ? 2 : 1));
            assert(decoded.region.planes[1].originX == 0
                && decoded.region.planes[1].originY == 0);

            foreach (oy; 0 .. 2)
                foreach (ox; 0 .. 2)
                {
                    auto roi = decodeJpegRegion(encoded[0 .. written.written], ox, oy,
                        3, 2);
                    assert(roi.ok);
                    assert(roi.region.originX == ox && roi.region.originY == oy);
                    assert(roi.region.info.width == 3 && roi.region.info.height == 2);
                    assert(roi.region.planes[0].originX == ox
                        && roi.region.planes[0].originY == oy);
                    auto chroma = roi.region.planes[1];
                    assert(chroma.info.role == ComponentRole.chromaBlue);
                    assert(chroma.referenceOffsetX.numerator == ox % 2
                        && chroma.referenceOffsetX.denominator == 2);
                    assert(chroma.referenceOffsetY.numerator
                        == (sampling == Sampling.s420 ? oy % 2 : 0));
                    assert(chroma.referenceOffsetY.denominator
                        == (sampling == Sampling.s420 ? 2 : 1));
                    auto sx = sampleCenter(chroma.originX, 0,
                        chroma.info.geometry.horizontalFactor,
                        chroma.referenceOffsetX);
                    auto sy = sampleCenter(chroma.originY, 0,
                        chroma.info.geometry.verticalFactor,
                        chroma.referenceOffsetY);
                    assert(sx.valid && sy.valid);
                }

            // Boundary-ending and one-pixel windows must retain the same public
            // origin/phase contract; these are the cases most likely to expose
            // accidental floor-division or zero-sized plane handling.
            foreach (xy; [[size_t(0), size_t(0)], [size_t(4), size_t(0)],
                [size_t(0), size_t(2)], [size_t(4), size_t(2)]])
            {
                auto edge = decodeJpegRegion(encoded[0 .. written.written],
                    xy[0], xy[1], 1, 1);
                assert(edge.ok);
                assert(edge.region.info.width == 1 && edge.region.info.height == 1);
                assert(edge.region.originX == xy[0] && edge.region.originY == xy[1]);
                auto edgeChroma = edge.region.planes[1];
                assert(edgeChroma.width >= 1 && edgeChroma.height >= 1);
                assert(edgeChroma.referenceOffsetX.numerator == xy[0] % 2);
                assert(edgeChroma.referenceOffsetY.numerator
                    == (sampling == Sampling.s420 ? xy[1] % 2 : 0));
            }

            auto invalid = decodeJpegRegion(encoded[0 .. written.written],
                width, 0, 1, 1);
            assert(!invalid.ok && invalid.error == TiffDecodeError.invalidRegion);
        }
    }
}
