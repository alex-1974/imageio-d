module codec_selection;

import imageio;
import std.file : read, write;
import transport : MemorySink, MemorySource;

private enum hasTiff = formatCapabilities(ImageFormat.tiff, ImageIODirection.read).available;
private enum hasPng = formatCapabilities(ImageFormat.png, ImageIODirection.read).available;
private enum hasJpeg = formatCapabilities(ImageFormat.jpeg, ImageIODirection.read).available;

// Check what a source consumer can actually import, independently of the
// runtime dispatch in the linked library.
static assert(__traits(compiles, { import imageio.tiff : decodeRegion; }) == hasTiff);
static assert(__traits(compiles, { import imageio.tiff_write : writeClassicTiff; }) == hasTiff);
static assert(__traits(compiles, { import imageio.png_read : readPng; }) == hasPng);
static assert(__traits(compiles, { import imageio.png_write : writePng; }) == hasPng);
static assert(__traits(compiles, { import imageio.jpeg_io : readJpeg, writeJpeg; }) == hasJpeg);
static assert(__traits(compiles, { import imageio.tiff : decodeJpegPlanes; }) == hasJpeg);
static assert(__traits(compiles, { import imageio.tiff_jpeg_write : writeBigTiffJpegTiles; })
    == (hasTiff && hasJpeg));

void main(string[] args)
{
    assert(args.length == 11);
    const tiff = args[1] == "yes";
    const png = args[2] == "yes";
    const jpeg = args[3] == "yes";
    const bmp = args[4] == "yes";
    const tga = args[5] == "yes";
    const netpbm = args[6] == "yes";
    const qoi = args[7] == "yes";
    const gif = args[8] == "yes";
    const icons = args[9] == "yes";
    assert(hasTiff == tiff && hasPng == png && hasJpeg == jpeg);

    static immutable ubyte[] tiffHeader = ['I', 'I', 42, 0, 8, 0, 0, 0];
    static immutable ubyte[] bigHeader = ['I', 'I', 43, 0, 8, 0, 0, 0,
        16, 0, 0, 0, 0, 0, 0, 0];
    static immutable ubyte[] pngHeader = [137, 80, 78, 71, 13, 10, 26, 10];
    static immutable ubyte[] jpegHeader = [0xff, 0xd8, 0xff];

    checkFormat(ImageFormat.tiff, tiff, tiffHeader);
    checkFormat(ImageFormat.bigTiff, tiff, bigHeader);
    checkFormat(ImageFormat.png, png, pngHeader);
    foreach (direction; [ImageIODirection.read, ImageIODirection.write])
        assert(formatCapabilities(ImageFormat.png, direction).supports(FormatVariant.pngAnimation) == png);
    if (!png)
    {
        assert(readAnimationFrame(pngHeader, 0).error == ImageReadError.unsupportedFormat);
        assert(writeAnimation(new MemorySink, AnimationEncodeRequest(ImageFormat.png), null).error
            == ImageWriteError.unsupportedFormat);
    }
    checkFormat(ImageFormat.jpeg, jpeg, jpegHeader);

    checkRaster(ImageFormat.bmp, bmp);
    checkRaster(ImageFormat.dib, bmp);
    checkRaster(ImageFormat.tga, tga);
    checkRaster(ImageFormat.netpbm, netpbm);
    checkRaster(ImageFormat.qoi, qoi);

    foreach (direction; [ImageIODirection.read, ImageIODirection.write])
    {
        assert(formatCapabilities(ImageFormat.gif, direction).supports(FormatVariant.gifAnimation) == gif);
        const gifMagic = cast(const(ubyte)[])"GIF89a";
        assert(probeImageFormat(new MemorySource(gifMagic), direction) ==
            FormatProbeResult(ImageFormat.gif, gif ? FormatProbeStatus.recognized : FormatProbeStatus.unavailable));
    }
    AnimationEncodeRequest gifRequest = AnimationEncodeRequest(ImageFormat.gif, 1, 1, 1, 1,
        AnimationPixelFormat.indexed8);
    gifRequest.palette.length = 2;
    gifRequest.palette.entries[0] = [255, 0, 0, 255];
    gifRequest.palette.entries[1] = [0, 255, 0, 255];
    auto gifSink = new MemorySink;
    const singlePixel = cast(const(ubyte)[])"\x01";
    const gifResult = writeAnimation(gifSink, gifRequest,
        (size_t) @safe => AnimationFrameInput(
            AnimationFrameControl(ImageWindow(0, 0, 1, 1)), singlePixel, 1));
    if (gif)
        assert(gifResult.complete && readAnimationFrame(gifSink.data, 0).region.data == singlePixel);
    else
        assert(gifResult.error == ImageWriteError.unsupportedFormat
            && readAnimationFrame(cast(const(ubyte)[])"GIF89a", 0).error == ImageReadError.unsupportedFormat);

    checkIcons(icons, png);

    const unknown = ImageEncodeRequest(ImageFormat.unknown, 1, 1);
    assert(writeImage(null, unknown, null, 0).error == ImageWriteError.sinkFailure);

    foreach (direction; [ImageIODirection.read, ImageIODirection.write])
    {
        const tiles = formatCapabilities(ImageFormat.bigTiff, direction).profiles;
        bool embeddedJpeg;
        foreach (profile; tiles)
            foreach (encoding; profile.tiffEncodings)
                embeddedJpeg |= encoding == TiffBlockEncoding.baselineJpeg;
        assert(embeddedJpeg == (tiff && jpeg));
    }

    auto legacy = new MemorySink;
    ubyte[1] pixel = 38;
    const legacyWrite = writeImage(legacy,
        ImageWriteRequest(ImageWriteFormat.tiff, 1, 1, 1, 1, 1, pixel[], 1));
    assert(legacyWrite.complete == tiff);
    if (!tiff)
        assert(legacyWrite.error == ImageWriteError.unsupportedFormat);

    static if (hasTiff && hasJpeg)
    {
        import imageio : TiffTileWriteInfo, writeBigTiffJpegTiles;
        foreach (width; [16U, 32U])
        {
            auto sink = new MemorySink;
            ubyte[512] pixels = 76;
            assert(writeBigTiffJpegTiles(sink, TiffTileWriteInfo(width, 16, 16, 16, 1, 1),
                pixels[0 .. width * 16], width).complete);
            auto decoded = readImage(sink.data);
            assert(decoded.complete && decoded.inspection.format == ImageFormat.bigTiff);
            assert(decoded.inspection.tiff.compression == 7);
            assert(decoded.region.info.width == width && decoded.region.info.height == 16);
            assert(decoded.cost.blocksDecoded == width / 16);
            assert(decoded.region.data.length == width * 16);
            foreach (sample; decoded.region.data)
                assert(sample >= 74 && sample <= 78);
            if (width == 16)
                write(args[10], sink.data);
        }
    }
    else static if (hasTiff)
    {
        const encoded = cast(const(ubyte)[])read(args[10]);
        auto info = inspectImage(encoded);
        assert(info.complete && info.tiff.compression == 7);
        assert(readImage(encoded).error == ImageReadError.unsupportedRepresentation);
    }
}

private void checkFormat(ImageFormat format, bool enabled, immutable(ubyte)[] header)
{
    foreach (direction; [ImageIODirection.read, ImageIODirection.write])
    {
        const caps = formatCapabilities(format, direction);
        assert(caps.available == enabled);
        const probe = probeImageFormat(new MemorySource(header), direction);
        assert(probe.format == format);
        assert(probe.status == (enabled ? FormatProbeStatus.recognized : FormatProbeStatus.unavailable));
    }

    auto sink = new MemorySink;
    ubyte[256] pixels = 76;
    const request = ImageEncodeRequest(format, 16, 16);
    const encoded = writeImage(sink, request, pixels[], 16);

    if (!enabled)
    {
        assert(encoded.error == ImageWriteError.unsupportedFormat && sink.data.length == 0);
        assert(writeImageFile("", request, pixels[], 16).error == ImageWriteError.unsupportedFormat);
        const inspected = inspectImage(header);
        assert(inspected.format == format && inspected.error == ImageReadError.unsupportedFormat);
        assert(readImage(header).error == ImageReadError.unsupportedFormat);
        assert(inspectImageMetadata(format, header, null).error == ImageReadError.unsupportedFormat);
        assert(inspectImageMetadata(format, header, null, MetadataLimits(0)).error
            == ImageReadError.unsupportedFormat);
        return;
    }

    assert(encoded.complete);
    assert(inspectImage(sink.data).format == format);
    auto decoded = readImage(sink.data);
    assert(decoded.complete);
    if (format == ImageFormat.jpeg)
    {
        assert(decoded.region.planes.length == 1);
        foreach (sample; decoded.region.planes[0].data)
            assert(sample >= 74 && sample <= 78);
    }
    else
        assert(decoded.region.data == pixels[]);
}

private void checkRaster(ImageFormat format, bool enabled)
{
    foreach (direction; [ImageIODirection.read, ImageIODirection.write])
        assert(formatCapabilities(format, direction).available == enabled);

    static immutable ubyte[] bmpHeader = ['B', 'M'];
    static immutable ubyte[] netpbmHeader = ['P', '6'];
    static immutable ubyte[] qoiHeader = ['q', 'o', 'i', 'f'];
    const header = format == ImageFormat.bmp ? bmpHeader : format == ImageFormat.netpbm
        ? netpbmHeader : format == ImageFormat.qoi ? qoiHeader : null;
    if (header.length)
    {
        const probe = probeImageFormat(new MemorySource(header));
        assert(probe.format == format);
        assert(probe.status == (enabled ? FormatProbeStatus.recognized : FormatProbeStatus.unavailable));
    }

    auto sink = new MemorySink;
    ubyte[3] rgb = [13, 74, 231];
    const request = ImageEncodeRequest(format, 1, 1, 3);
    const written = writeImage(sink, request, rgb[], rgb.length);
    if (!enabled)
    {
        assert(written.error == ImageWriteError.unsupportedFormat && sink.data.length == 0);
        assert(inspectImage(format, header).error == ImageReadError.unsupportedFormat);
        assert(readImage(format, header).error == ImageReadError.unsupportedFormat);
        assert(writeImageFile("", request, rgb[], rgb.length).error == ImageWriteError.unsupportedFormat);
        return;
    }
    assert(written.complete);
    assert(readImage(format, sink.data).region.data == rgb[]);
}

private void checkIcons(bool icons, bool png)
{
    foreach (direction; [ImageIODirection.read, ImageIODirection.write])
    {
        const ico = formatCapabilities(ImageFormat.ico, direction);
        assert(ico.supports(FormatVariant.icoDib32) == icons);
        assert(ico.supports(FormatVariant.icoPng) == (icons && png));
        assert(formatCapabilities(ImageFormat.icns, direction).supports(FormatVariant.icnsPng)
            == (icons && png));
    }
    const header = cast(const(ubyte)[])"\0\0\x01\0";
    assert(probeImageFormat(new MemorySource(header)) ==
        FormatProbeResult(ImageFormat.ico, icons ? FormatProbeStatus.recognized : FormatProbeStatus.unavailable));
    const mask = cast(const(ubyte)[])"\0";
    const pixels = cast(const(ubyte)[])"\x11\x22\x33";
    auto sink = new MemorySink;
    const entries = [IconWriteEntry(IconPayload.dib32, 1, 1, pixels,
        rowStride: 3, andMask: mask)];
    const written = writeIcon(sink, ImageFormat.ico, entries);
    if (icons)
        assert(written.complete && readIconRepresentation(sink.data, 0).region.data == pixels);
    else
        assert(written.error == ImageWriteError.unsupportedFormat
            && inspectIcon(header).error == ImageReadError.unsupportedFormat);
}
