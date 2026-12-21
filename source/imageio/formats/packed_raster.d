/** Shared row movement for the admitted byte-aligned BMP, DIB and TGA layouts. */
module imageio.formats.packed_raster;

import imageio.core.selection : bmpEnabled, tgaEnabled;

static if (bmpEnabled || tgaEnabled)
{
    import imageio.format : ImageFormat;
    import imageio.io : ImageReadError, ImageWriteError, ImageWriteResult, mapSinkFailure;
    import imageio.read : ImageReadCost, ImageReadLimits, ImageReadOutcome, ImageReadPath,
        ImageWindow, Operation, RasterStorageInfo, selectWindow, windowFits;
    import imageio.region : AlphaInfo, ByteOrder, ImageRegion, ImageRegionInfo, MetadataState,
        PixelLayout, PixelStorage, SampleFormat, SampleNumericType, SamplePacking,
        SampleRepresentation, SourceModel;
    import transport : ByteSink;

    package(imageio) struct PackedRaster
    {
        uint width, height;
        ubyte components;
        RasterStorageInfo storage;
        AlphaInfo alpha = AlphaInfo(MetadataState.absent);
    }

    package(imageio) ushort little16(scope const(ubyte)[] bytes, size_t offset)
    @safe pure nothrow @nogc
    {
        return cast(ushort)(bytes[offset] | (bytes[offset + 1] << 8));
    }

    package(imageio) uint little32(scope const(ubyte)[] bytes, size_t offset)
    @safe pure nothrow @nogc
    {
        return little16(bytes, offset) | (cast(uint)little16(bytes, offset + 2) << 16);
    }

    package(imageio) void putLittle16(scope ubyte[] bytes, size_t offset, ushort value)
    @safe pure nothrow @nogc
    {
        bytes[offset] = cast(ubyte)value;
        bytes[offset + 1] = cast(ubyte)(value >> 8);
    }

    package(imageio) void putLittle32(scope ubyte[] bytes, size_t offset, uint value)
    @safe pure nothrow @nogc
    {
        putLittle16(bytes, offset, cast(ushort)value);
        putLittle16(bytes, offset + 2, cast(ushort)(value >> 16));
    }

    // Layouts admitted by both codecs bound the product to fewer than 64 bits.
    package(imageio) ulong pixelEnd(PackedRaster raster) @safe pure nothrow @nogc
    {
        return raster.storage.pixelOffset + raster.storage.rowStrideBytes * raster.height;
    }

    private size_t axisIndex(size_t logical, size_t length, bool reversed)
    @safe pure nothrow @nogc
    {
        return reversed ? length - 1 - logical : logical;
    }

    private void copyPixel(scope ubyte[] destination, scope const(ubyte)[] source,
        ubyte components) @safe pure nothrow @nogc
    {
        if (components == 1)
        {
            destination[0] = source[0];
            return;
        }
        destination[0] = source[2];
        destination[1] = source[1];
        destination[2] = source[0];
        if (components == 4)
            destination[3] = source[3];
    }

    // The codec has already verified the full on-disk pixel extent.
    package(imageio) ImageReadOutcome readPacked(ImageFormat format, PackedRaster raster,
        scope const(ubyte)[] encoded, Operation operation, ImageWindow requested,
        ImageReadLimits limits) @safe
    {
        ImageReadOutcome result;
        auto info = ImageRegionInfo(raster.width, raster.height, raster.components,
            SampleFormat.u8, PixelLayout.interleaved);
        info.sourceModel = raster.components == 1 ? SourceModel.gray : SourceModel.rgb;
        info.representation.samples = SampleRepresentation(SampleNumericType.unsignedInteger,
            8, SamplePacking.byteAligned, ByteOrder.notApplicable, MetadataState.known);
        info.representation.palette = MetadataState.absent;
        info.representation.cfa = MetadataState.absent;
        info.representation.alpha = raster.alpha;
        result.inspection.error = ImageReadError.none;
        result.inspection.format = format;
        result.inspection.info = info;
        result.inspection.rasterStorage = raster.storage;
        if (operation == Operation.inspect)
            return result;

        const window = selectWindow(operation, requested, info);
        if (!windowFits(window, info.width, info.height))
        {
            result.inspection.error = ImageReadError.invalidRegion;
            return result;
        }
        if (window.width > limits.maximumPixels / window.height
            || window.width > limits.maximumOutputBytes / window.height / raster.components)
        {
            result.inspection.error = ImageReadError.sizeLimit;
            return result;
        }

        info.width = window.width;
        info.height = window.height;
        info.rowStrideBytes = window.width * raster.components;
        info.sampleStrideBytes = raster.components;
        auto output = new ubyte[info.rowStrideBytes * window.height];
        const storedBytes = raster.storage.bitsPerPixel / 8;
        const pixelOffset = cast(size_t)raster.storage.pixelOffset;
        const storedStride = cast(size_t)raster.storage.rowStrideBytes;
        foreach (y; 0 .. window.height)
        {
            const row = pixelOffset
                + axisIndex(window.y + y, raster.height, !raster.storage.topDown) * storedStride;
            const outputRow = y * info.rowStrideBytes;
            if (raster.components == 1 && !raster.storage.rightToLeft)
            {
                const start = row + window.x;
                output[outputRow .. outputRow + window.width] = encoded[start .. start + window.width];
                continue;
            }
            foreach (x; 0 .. window.width)
            {
                const source = row
                    + axisIndex(window.x + x, raster.width, raster.storage.rightToLeft) * storedBytes;
                copyPixel(output[outputRow + x * raster.components .. $], encoded[source .. $],
                    raster.components);
            }
        }
        result.region = ImageRegion(info, window.x, window.y, output, null, PixelStorage.owned);
        result.cost = ImageReadCost(ImageReadPath.rasterRows, encoded.length,
            output.length, output.length, 0);
        return result;
    }

    // Width and height have already been checked to be nonzero.
    package(imageio) ImageWriteError checkSource(PackedRaster raster,
        scope const(ubyte)[] pixels, size_t stride) @safe pure nothrow @nogc
    {
        const rowBytes = cast(ulong)raster.width * raster.components;
        if (rowBytes > stride)
            return ImageWriteError.invalidDimensions;
        if (rowBytes > pixels.length || raster.height - 1 > (pixels.length - rowBytes) / stride)
            return ImageWriteError.truncatedInput;
        return ImageWriteError.none;
    }

    // The encoded and source extents are checked before this function is called.
    package(imageio) void storePixels(PackedRaster raster, scope ubyte[] output,
        scope const(ubyte)[] pixels, size_t stride) @safe
    {
        const storedBytes = raster.storage.bitsPerPixel / 8;
        const pixelOffset = cast(size_t)raster.storage.pixelOffset;
        const storedStride = cast(size_t)raster.storage.rowStrideBytes;
        foreach (y; 0 .. cast(size_t)raster.height)
        {
            const row = pixelOffset
                + axisIndex(y, raster.height, !raster.storage.topDown) * storedStride;
            if (raster.components == 1 && !raster.storage.rightToLeft)
            {
                output[row .. row + raster.width] = pixels[y * stride .. y * stride + raster.width];
                continue;
            }
            foreach (x; 0 .. cast(size_t)raster.width)
            {
                const destination = row
                    + axisIndex(x, raster.width, raster.storage.rightToLeft) * storedBytes;
                copyPixel(output[destination .. $], pixels[y * stride + x * raster.components .. $],
                    raster.components);
            }
        }
    }

    package(imageio) ImageWriteResult writePacked(ByteSink sink, scope const(ubyte)[] output) @safe
    {
        const written = sink.write(output);
        if (written.hasError)
            return mapSinkFailure(written.error().bytesWritten, written.error().kind);
        if (!written.hasValue || written.value().bytesWritten > output.length)
            return ImageWriteResult(ImageWriteError.sinkFailure);
        const count = written.value().bytesWritten;
        return ImageWriteResult(count == output.length
            ? ImageWriteError.none : ImageWriteError.sinkFailure, count);
    }
}
