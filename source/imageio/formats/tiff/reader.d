module imageio.formats.tiff.reader;

import imageio.core.selection : tiffEnabled;

static if (tiffEnabled)
{
    import imageio.format : ImageFormat;
    import imageio.io : ImageReadError;
    import imageio.read : ImageReadLimits, ImageReadOutcome, ImageInspection, ImageWindow,
        ImageReadCost, ImageReadPath, Operation, failed, windowFits, selectWindow;
    import imageio.region : ImageRegion, ImageRegionInfo, PixelLayout, PixelStorage, SampleFormat;

    private alias F = ImageFormat;
    private alias E = ImageReadError;

    import imageio.read : BoundedSource;
    import imageio.region : SampleNumericType;
    import imageio.tiff : TiffDecodeError, TiffInspectionError, TiffScratch, decodeInfo, inspectTiff;
    import transport : MemorySource, ReadError;

    package(imageio) ImageReadOutcome readTiffMemory(scope const(ubyte)[] encoded, ImageFormat format,
        Operation operation, ImageWindow window, ImageReadLimits limits) @trusted
    {
        // transport's MemorySource stores a slice. Both adapters stay within
        // this synchronous call; neither adapter nor its borrowed bytes is
        // reachable from the result.
        auto source = new BoundedSource(new MemorySource(encoded), limits.maximumEncodedBytes);
        return readTiffImage(source, format, operation, window, limits);
    }

    private E inspectTiffError(TiffInspectionError error) @safe pure nothrow @nogc
    {
        final switch (error)
        {
            case TiffInspectionError.none: return E.none;
            case TiffInspectionError.truncated: return E.truncatedInput;
            case TiffInspectionError.sourceFailure: return E.sourceFailure;
            case TiffInspectionError.unsupportedVersion: return E.unsupportedRepresentation;
            case TiffInspectionError.invalidMagic, TiffInspectionError.invalidByteOrder,
                 TiffInspectionError.invalidRange: return E.malformedInput;
        }
    }

    private E decodeTiffError(TiffDecodeError error) @safe pure nothrow @nogc
    {
        final switch (error)
        {
            case TiffDecodeError.none: return E.none;
            case TiffDecodeError.unsupportedFormat: return E.unsupportedFormat;
            case TiffDecodeError.invalidRegion: return E.invalidRegion;
            case TiffDecodeError.unsupportedLayout: return E.unsupportedRepresentation;
            case TiffDecodeError.sourceFailure: return E.sourceFailure;
            case TiffDecodeError.truncated: return E.truncatedInput;
        }
    }

    package(imageio) ImageReadOutcome readTiffImage(BoundedSource source, ImageFormat format,
        Operation operation, ImageWindow window, ImageReadLimits limits) @safe
    {
        source.scratch = TiffScratch(limits.maximumScratchBytes);
        auto tiff = inspectTiff(source, &source.scratch);
        if (source.exceeded || source.scratch.exceeded || !tiff.ok)
            return failed(source.exceeded || source.scratch.exceeded ? E.sizeLimit
                : inspectTiffError(tiff.error), format);
        const bits = tiff.info.bitsPerSample;
        auto info = ImageRegionInfo(tiff.info.width, tiff.info.height, tiff.info.samplesPerPixel,
            bits == 16 ? SampleFormat.u16 : SampleFormat.u8,
            tiff.info.planarConfiguration == 2 ? PixelLayout.planar : PixelLayout.interleaved);
        info.representation = tiff.info.representation;
        auto result = ImageReadOutcome(ImageInspection(E.none, format, info, tiff.info));
        if (operation == Operation.inspect)
            return result;

        window = selectWindow(operation, window, info);
        if (!windowFits(window, info.width, info.height))
            result.inspection.error = E.invalidRegion;
        else if (info.representation.samples.numericType != SampleNumericType.unsignedInteger
            || (bits != 8 && bits != 16) || info.componentCount == 0 || info.componentCount > 4)
            result.inspection.error = E.unsupportedRepresentation;
        else if (window.width > limits.maximumPixels / window.height
            || window.width > limits.maximumOutputBytes / window.height / info.componentCount / (bits / 8))
            result.inspection.error = E.sizeLimit;
        else
        {
            auto decoded = decodeInfo(source, tiff.info, window.x, window.y,
                window.width, window.height, &source.scratch);
            result.inspection.error = source.exceeded || source.scratch.exceeded ? E.sizeLimit
                : decodeTiffError(decoded.error);
            if (result.inspection.error == E.sourceFailure
                && (source.lastError == ReadError.endOfSource || source.lastError == ReadError.invalidRange))
                result.inspection.error = E.truncatedInput;
            if (result.complete)
            {
                result.region = decoded.region;
                result.cost = ImageReadCost(ImageReadPath.tiffBlocks, source.bytesRead,
                    source.scratch.blockBytesDecoded, decoded.region.data.length,
                    source.scratch.blocksDecoded);
            }
        }
        return result;
    }
}
