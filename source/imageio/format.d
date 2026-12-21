/** Signature probing and discovery of the built-in format-specific codecs. */
module imageio.format;

import imageio.core.selection : tiffEnabled, pngEnabled, jpegEnabled, bmpEnabled, tgaEnabled,
    netpbmEnabled, qoiEnabled, gifEnabled, iconsEnabled;
import transport : ByteSource, ReadError, ReadLimits;

/** Container identifier. $(D tiff) denotes classic TIFF in the neutral API. */
enum ImageFormat : ubyte
{
    unknown,
    tiff,
    bigTiff,
    jpeg,
    png,
    bmp,
    dib,
    tga,
    netpbm,
    qoi,
    gif,
    ico,
    icns,
    webp
}

/// Direction of the requested codec operation.
enum ImageIODirection : ubyte { read, write }

/** Result of a fixed-prefix probe, before format-specific inspection. */
enum FormatProbeStatus : ubyte
{
    unknown,     /// No matching signature, including empty input.
    recognized,  /// Signature matched and a codec is available for the direction.
    unavailable, /// Signature matched but no codec is available for the direction.
    truncated,   /// Incomplete prefix consistent with a known signature or header.
    malformed,   /// A matched prefix contains an invalid fixed-header field.
    sourceFailure /// The transport could not supply the prefix.
}

/** Format is known once identifying bytes match, even on a header error.
    The initial result describes an unknown signature.
 */
struct FormatProbeResult
{
    ImageFormat format;
    FormatProbeStatus status;
}

/// Qualified container layouts or codec modes.
enum FormatVariant : ubyte
{
    tiffStrips, tiffTiles, tiffSubIfdTraversal,
    jpegBaseline, jpegProgressive, jpegCmyk,
    pngNonInterlaced, pngAdam7, pngAnimation,
    bmpInfoRgb24, bmpInfoRgb32, tgaGray8, tgaTrueColor24, tgaTrueColor32,
    netpbmP4, netpbmP5, netpbmP6, qoiRgb, qoiRgba, gifAnimation,
    icoDib4, icoDib8, icoDib32, icoPng, icnsPng
}

/// QOI 1.0 header colour-space code, without sample conversion.
enum QoiColorSpace : ubyte { sRgb, linear }

/// TIFF block encodings supported for a particular strip or tile profile.
enum TiffBlockEncoding : ubyte { uncompressed, deflate, packBits, lzw, baselineJpeg }

/** A supported variant and its TIFF block encodings, if applicable.
    Encoding lists describe available paths. Sample and metadata restrictions
    still apply per path, including the UInt8 restriction for JPEG blocks.
    Use $(D FormatCapabilities.supports) to test whether a profile exists.
 */
struct FormatProfile
{
    FormatVariant variant; /// The initial variant is TIFF strips.
    immutable(TiffBlockEncoding)[] tiffEncodings; /// Empty for non-TIFF codecs.
}

/// Layouts of pixel buffers accepted or returned by the format-specific APIs.
enum FormatPixelLayout : ubyte { interleaved, planar, packedGray, paletteIndices }

/** Technical fields available for inspection or explicit encoding.
    The list is direction-specific and does not imply arbitrary metadata transfer.
 */
enum FormatMetadata : ubyte
{
    tiffTags, geoKeyDirectory, geoAffineTags, noDataAscii, subIfdPresence,
    exif, icc, jpegComponentSignal, pngPalette, pngText,
    iptc, xmp, opaqueMetadata, alphaSignal, cfaSignal, netpbmMaxValue, qoiColorSpace, animationControl, gifPalette,
    iconDirectory, iconPalette, iconAndMask
}

/// Encoded input or output access used by the codec.
enum FormatByteAccess : ubyte { none, rangedSource, inputSlice, byteSink }

/// Region reading paths offered by the codec.
enum FormatRegionAccess : ubyte
{
    none,
    tiffBlocks,       /// Reads intersecting strips or tiles and supporting tables.
    jpegSequential,   /// In-memory entropy scan or restart-indexed decode.
    rasterRows,       /// Direct extraction from uncompressed raster rows.
    qoiScan           /// Sequential QOI scan, keeping only the requested window.
}

/** Capabilities of built-in format-specific APIs in one direction.
    No profiles means unavailable, including for the initial value.
    Layouts and bit depths describe the available paths collectively.
    Check the format-specific API for permitted combinations and limits.
*/
struct FormatCapabilities
{
    immutable(FormatProfile)[] profiles; /// Supported variants.
    immutable(FormatPixelLayout)[] layouts; /// Pixel-buffer layouts.
    immutable(ubyte)[] bitDepths; /// Unsigned bits per sample or palette index.
    immutable(FormatMetadata)[] metadata; /// Technical support in this direction.
    FormatByteAccess byteAccess;
    FormatRegionAccess regionAccess;
    ulong defaultMaximumPixels; /// Zero means no common pixel count limit.
    size_t defaultMaximumInputBytes; /// Zero means no common encoded input limit.
    bool hasMaximumOutputBytesOption; /// Writer accepts an encoded byte budget.

    /// Whether this build offers a codec operation in the requested direction.
    @property bool available() const @safe pure nothrow @nogc
    {
        return profiles.length != 0;
    }

    /// Whether the requested variant is available in this direction.
    bool supports(FormatVariant variant) const @safe pure nothrow @nogc
    {
        foreach (ref profile; profiles)
            if (profile.variant == variant)
                return true;
        return false;
    }
}

private alias V = FormatVariant;
private alias E = TiffBlockEncoding;
private alias L = FormatPixelLayout;
private alias M = FormatMetadata;

static if (tiffEnabled)
{
    static if (jpegEnabled)
        private immutable tiffEncodings = [E.uncompressed, E.deflate, E.packBits,
            E.lzw, E.baselineJpeg];
    else
        private immutable tiffEncodings = [E.uncompressed, E.deflate, E.packBits, E.lzw];
    private immutable tiffReadProfiles = [
        FormatProfile(V.tiffStrips, tiffEncodings), FormatProfile(V.tiffTiles, tiffEncodings)];
    private immutable tiffStripWriteProfiles = [
        FormatProfile(V.tiffStrips, [E.uncompressed])];
    private immutable bigTiffWriteProfiles = [
        FormatProfile(V.tiffStrips, [E.uncompressed]), FormatProfile(V.tiffTiles, tiffEncodings)];
    private immutable FormatCapabilities tiffRead = FormatCapabilities(
        tiffReadProfiles, [L.interleaved], [8, 16],
        [M.tiffTags, M.geoKeyDirectory, M.geoAffineTags, M.noDataAscii, M.subIfdPresence,
            M.iptc, M.xmp, M.icc, M.opaqueMetadata, M.alphaSignal, M.cfaSignal],
        FormatByteAccess.rangedSource, FormatRegionAccess.tiffBlocks);

    private immutable FormatCapabilities tiffWrite = FormatCapabilities(
        tiffStripWriteProfiles, [L.interleaved], [8, 16], [M.geoKeyDirectory, M.noDataAscii],
        FormatByteAccess.byteSink, FormatRegionAccess.none, 0, 0, true);

    private immutable FormatCapabilities bigTiffWrite = FormatCapabilities(
        bigTiffWriteProfiles, [L.interleaved], [8, 16], [M.geoKeyDirectory, M.noDataAscii],
        FormatByteAccess.byteSink, FormatRegionAccess.none, 0, 0, true);
}
static if (jpegEnabled)
{
    import compression.jpeg : JpegLimits = Limits;
    private immutable jpegProfiles = [FormatProfile(V.jpegBaseline)];

    private immutable FormatCapabilities jpegRead = FormatCapabilities(
        jpegProfiles, [L.interleaved, L.planar], [8],
        [M.exif, M.icc, M.jpegComponentSignal, M.iptc, M.xmp, M.opaqueMetadata],
        FormatByteAccess.inputSlice, FormatRegionAccess.jpegSequential,
        JpegLimits.init.maxPixels, JpegLimits.init.maxFileBytes);

    private immutable FormatCapabilities jpegWrite = FormatCapabilities(
        jpegProfiles, [L.interleaved], [8], [M.exif, M.icc], FormatByteAccess.byteSink,
        FormatRegionAccess.none, JpegLimits.init.maxPixels, 0, true);
}
package enum pngDefaultMaximumPixels = 64 * 1024 * 1024;
package immutable ubyte[8] pngSignature = [137, 80, 78, 71, 13, 10, 26, 10];

static if (pngEnabled)
{
    private immutable pngProfiles = [FormatProfile(V.pngNonInterlaced), FormatProfile(V.pngAnimation)];

    private immutable FormatCapabilities pngRead = FormatCapabilities(
        pngProfiles, [L.interleaved, L.packedGray, L.paletteIndices], [1, 2, 4, 8, 16],
        [M.pngText, M.pngPalette, M.exif, M.icc, M.xmp, M.iptc, M.opaqueMetadata, M.alphaSignal, M.animationControl],
        FormatByteAccess.inputSlice, FormatRegionAccess.none,
        pngDefaultMaximumPixels);

    private immutable FormatCapabilities pngWrite = FormatCapabilities(
        pngProfiles, [L.interleaved, L.packedGray, L.paletteIndices], [1, 2, 4, 8, 16],
        [M.pngPalette, M.pngText, M.animationControl], FormatByteAccess.byteSink, FormatRegionAccess.none, 0, 0, true);
}

static if (bmpEnabled || tgaEnabled || netpbmEnabled || qoiEnabled || gifEnabled || iconsEnabled)
{
    import imageio.read : ImageReadLimits;
}
static if (bmpEnabled)
{
    private immutable bmpProfiles = [
        FormatProfile(V.bmpInfoRgb24), FormatProfile(V.bmpInfoRgb32)];
    private immutable FormatCapabilities bmpRead = FormatCapabilities(
        bmpProfiles, [L.interleaved], [8], [], FormatByteAccess.inputSlice,
        FormatRegionAccess.rasterRows, ImageReadLimits.init.maximumPixels,
        ImageReadLimits.init.maximumEncodedBytes);
    private immutable FormatCapabilities bmpWrite = FormatCapabilities(
        bmpProfiles, [L.interleaved], [8], [], FormatByteAccess.byteSink,
        FormatRegionAccess.none, 0, 0, true);
}
static if (tgaEnabled)
{
    private immutable tgaProfiles = [
        FormatProfile(V.tgaGray8), FormatProfile(V.tgaTrueColor24),
        FormatProfile(V.tgaTrueColor32)];
    private immutable FormatCapabilities tgaRead = FormatCapabilities(
        tgaProfiles, [L.interleaved], [8], [M.alphaSignal], FormatByteAccess.inputSlice,
        FormatRegionAccess.rasterRows, ImageReadLimits.init.maximumPixels,
        ImageReadLimits.init.maximumEncodedBytes);
    private immutable FormatCapabilities tgaWrite = FormatCapabilities(
        tgaProfiles, [L.interleaved], [8], [M.alphaSignal], FormatByteAccess.byteSink,
        FormatRegionAccess.none, 0, 0, true);
}

static if (netpbmEnabled)
{
    private immutable netpbmProfiles = [
        FormatProfile(V.netpbmP4), FormatProfile(V.netpbmP5), FormatProfile(V.netpbmP6)];
    private immutable FormatCapabilities netpbmRead = FormatCapabilities(
        netpbmProfiles, [L.packedGray, L.interleaved], [1, 8, 16], [M.netpbmMaxValue],
        FormatByteAccess.inputSlice, FormatRegionAccess.rasterRows,
        ImageReadLimits.init.maximumPixels, ImageReadLimits.init.maximumEncodedBytes);
    private immutable FormatCapabilities netpbmWrite = FormatCapabilities(
        netpbmProfiles, [L.packedGray, L.interleaved], [1, 8, 16], [M.netpbmMaxValue],
        FormatByteAccess.byteSink, FormatRegionAccess.none, 0, 0, true);
}
static if (qoiEnabled)
{
    private immutable qoiProfiles = [FormatProfile(V.qoiRgb), FormatProfile(V.qoiRgba)];
    private immutable FormatCapabilities qoiRead = FormatCapabilities(
        qoiProfiles, [L.interleaved], [8], [M.qoiColorSpace, M.alphaSignal],
        FormatByteAccess.inputSlice, FormatRegionAccess.qoiScan,
        ImageReadLimits.init.maximumPixels, ImageReadLimits.init.maximumEncodedBytes);
    private immutable FormatCapabilities qoiWrite = FormatCapabilities(
        qoiProfiles, [L.interleaved], [8], [M.qoiColorSpace, M.alphaSignal],
        FormatByteAccess.byteSink, FormatRegionAccess.none, 0, 0, true);
}

static if (gifEnabled)
{
    private immutable gifProfiles = [FormatProfile(V.gifAnimation)];
    private immutable FormatCapabilities gifRead = FormatCapabilities(
        gifProfiles, [L.paletteIndices], [8], [M.animationControl, M.gifPalette, M.alphaSignal],
        FormatByteAccess.inputSlice, FormatRegionAccess.none,
        ImageReadLimits.init.maximumPixels, ImageReadLimits.init.maximumEncodedBytes);
    private immutable FormatCapabilities gifWrite = FormatCapabilities(
        gifProfiles, [L.paletteIndices], [8], [M.animationControl, M.gifPalette, M.alphaSignal],
        FormatByteAccess.byteSink, FormatRegionAccess.none, 0, 0, true);
}

static if (iconsEnabled)
{
    static if (pngEnabled)
        private immutable icoProfiles = [FormatProfile(V.icoDib4), FormatProfile(V.icoDib8),
            FormatProfile(V.icoDib32), FormatProfile(V.icoPng)];
    else
        private immutable icoProfiles = [FormatProfile(V.icoDib4), FormatProfile(V.icoDib8),
            FormatProfile(V.icoDib32)];

    private immutable icoMetadata = [M.iconDirectory, M.iconPalette, M.iconAndMask, M.alphaSignal];
    private immutable FormatCapabilities icoRead = FormatCapabilities(
        icoProfiles, [L.paletteIndices, L.interleaved], [4, 8], icoMetadata,
        FormatByteAccess.inputSlice, FormatRegionAccess.none,
        ImageReadLimits.init.maximumPixels, ImageReadLimits.init.maximumEncodedBytes);
    private immutable FormatCapabilities icoWrite = FormatCapabilities(
        icoProfiles, [L.paletteIndices, L.interleaved], [4, 8], icoMetadata,
        FormatByteAccess.byteSink, FormatRegionAccess.none, 0, 0, true);

    static if (pngEnabled)
    {
        private immutable icnsProfiles = [FormatProfile(V.icnsPng)];
        private immutable FormatCapabilities icnsRead = FormatCapabilities(
            icnsProfiles, [L.interleaved], [8], [M.iconDirectory, M.alphaSignal],
            FormatByteAccess.inputSlice, FormatRegionAccess.none,
            ImageReadLimits.init.maximumPixels, ImageReadLimits.init.maximumEncodedBytes);
        private immutable FormatCapabilities icnsWrite = FormatCapabilities(
            icnsProfiles, [L.interleaved], [8], [M.iconDirectory, M.alphaSignal],
            FormatByteAccess.byteSink, FormatRegionAccess.none, 0, 0, true);
    }
}

/** Discover current built-in format-specific codec capabilities.
    These describe the bounded codecs, independently of dispatch via
    $(D writeImage). The arrays are immutable and may be retained.
    Unknown formats, disabled codecs and invalid directions return an unavailable descriptor.

    Examples:
    ---
    auto capabilities = formatCapabilities(ImageFormat.bigTiff, ImageIODirection.write);
    assert(capabilities.supports(FormatVariant.tiffTiles));
    assert(!formatCapabilities(ImageFormat.tiff, ImageIODirection.write)
        .supports(FormatVariant.tiffTiles));
    ---
 */
FormatCapabilities formatCapabilities(ImageFormat format, ImageIODirection direction)
@safe pure nothrow @nogc
{
    if (direction != ImageIODirection.read && direction != ImageIODirection.write)
        return FormatCapabilities.init;
    const reading = direction == ImageIODirection.read;
    switch (format)
    {
        static if (tiffEnabled)
        {
            case ImageFormat.tiff: return reading ? tiffRead : tiffWrite;
            case ImageFormat.bigTiff: return reading ? tiffRead : bigTiffWrite;
        }
        static if (jpegEnabled)
        {
            case ImageFormat.jpeg: return reading ? jpegRead : jpegWrite;
        }
        static if (pngEnabled)
        {
            case ImageFormat.png: return reading ? pngRead : pngWrite;
        }
        static if (bmpEnabled)
        {
            case ImageFormat.bmp, ImageFormat.dib: return reading ? bmpRead : bmpWrite;
        }
        static if (tgaEnabled)
        {
            case ImageFormat.tga: return reading ? tgaRead : tgaWrite;
        }
        static if (netpbmEnabled)
        {
            case ImageFormat.netpbm: return reading ? netpbmRead : netpbmWrite;
        }
        static if (qoiEnabled)
        {
            case ImageFormat.qoi: return reading ? qoiRead : qoiWrite;
        }
        static if (gifEnabled)
        {
            case ImageFormat.gif: return reading ? gifRead : gifWrite;
        }
        static if (iconsEnabled)
        {
            case ImageFormat.ico: return reading ? icoRead : icoWrite;
        }
        static if (iconsEnabled && pngEnabled)
        {
            case ImageFormat.icns: return reading ? icnsRead : icnsWrite;
        }
        default: return FormatCapabilities.init;
    }
}

package bool isCodecDisabled(ImageFormat format) @safe pure nothrow @nogc
{
    switch (format)
    {
        static if (!tiffEnabled)
        {
            case ImageFormat.tiff, ImageFormat.bigTiff: return true;
        }
        static if (!pngEnabled)
        {
            case ImageFormat.png: return true;
        }
        static if (!jpegEnabled)
        {
            case ImageFormat.jpeg: return true;
        }
        static if (!bmpEnabled)
        {
            case ImageFormat.bmp, ImageFormat.dib: return true;
        }
        static if (!tgaEnabled)
        {
            case ImageFormat.tga: return true;
        }
        static if (!netpbmEnabled)
        {
            case ImageFormat.netpbm: return true;
        }
        static if (!qoiEnabled)
        {
            case ImageFormat.qoi: return true;
        }
        static if (!gifEnabled)
        {
            case ImageFormat.gif: return true;
        }
        static if (!iconsEnabled)
        {
            case ImageFormat.ico: return true;
        }
        static if (!iconsEnabled || !pngEnabled)
        {
            case ImageFormat.icns: return true;
        }
        case ImageFormat.webp: return true; // RIFF inspection only.
        default: return false;
    }
}

/** Identify the container from an encoded source's fixed prefix.
    Reads up to eight bytes at offset zero and, for BigTIFF or RIFF, up to eight
    more at offset eight. It neither requests file size nor inspects image
    data or variant-specific payloads. A recognized prefix does not validate
    the rest of the resource or imply support for its particular variant.
    Packed DIB and TGA require an explicit format hint at read time.

    Params:
        source = Byte source starting at encoded offset zero. A null source
            or a non-EOF transport failure yields $(D FormatProbeStatus.sourceFailure).
        direction = Codec direction for the availability check.

    Returns:
        Container identity and explicit probe status. The transport remains
        caller-owned.

    Examples:
    ---
    import transport : MemorySource;
    auto detected = probeImageFormat(new MemorySource(
        cast(const(ubyte)[]) [0xff, 0xd8, 0xff, 0xe0]));
    assert(detected.format == ImageFormat.jpeg);
    assert(detected.status == FormatProbeStatus.recognized);
    ---
 */
FormatProbeResult probeImageFormat(ByteSource source,
    ImageIODirection direction = ImageIODirection.read) @safe
{
    alias S = FormatProbeStatus;
    alias F = ImageFormat;

    if (source is null)
        return FormatProbeResult(F.unknown, S.sourceFailure);

    ubyte[16] header;
    auto first = source.readSome(0, header[0 .. 8], ReadLimits(8));
    if (first.hasError)
        return first.error.kind == ReadError.endOfSource ? FormatProbeResult.init
            : FormatProbeResult(F.unknown, S.sourceFailure);
    if (!first.hasValue || first.value.bytesRead > 8)
        return FormatProbeResult(F.unknown, S.sourceFailure);
    const length = first.value.bytesRead;
    auto probe = probeImageBytes(header[0 .. length], direction);
    if (length != 8 || probe.status != S.truncated
        || (probe.format != F.bigTiff && header[0 .. 4] != cast(const(ubyte)[])"RIFF"))
        return probe;

    auto extended = source.readSome(8, header[8 .. 16], ReadLimits(8));
    if (extended.hasError)
        return FormatProbeResult(probe.format, extended.error.kind == ReadError.endOfSource
            ? S.truncated : S.sourceFailure);
    if (!extended.hasValue || extended.value.bytesRead > 8)
        return FormatProbeResult(probe.format, S.sourceFailure);
    return probeImageBytes(header[0 .. 8 + extended.value.bytesRead], direction);
}

/// Identify the container from a byte slice without retaining it or allocating.
package FormatProbeResult probeImageBytes(scope const(ubyte)[] bytes,
    ImageIODirection direction = ImageIODirection.read) @safe pure nothrow @nogc
{
    alias S = FormatProbeStatus;
    alias F = ImageFormat;

    const header = bytes[0 .. (bytes.length > 16 ? 16 : bytes.length)];
    const length = header.length;
    if (length == 0)
        return FormatProbeResult.init;

    F format;
    if (header[0] == 0xff && (length == 1 || header[1] == 0xd8))
    {
        format = length == 1 ? F.unknown : F.jpeg;
        if (length < 3)
            return FormatProbeResult(format, S.truncated);
        if (header[2] != 0xff)
            return FormatProbeResult(format, S.malformed);
    }
    else if (header[0] == pngSignature[0])
    {
        const identificationLength = length < 4 ? length : 4;
        if (header[0 .. identificationLength] != pngSignature[0 .. identificationLength])
            return FormatProbeResult.init;
        format = length < 4 ? F.unknown : F.png;
        const signatureLength = length < pngSignature.length ? length : pngSignature.length;
        if (header[0 .. signatureLength] != pngSignature[0 .. signatureLength])
            return FormatProbeResult(format, S.malformed);
        if (length < pngSignature.length)
            return FormatProbeResult(format, S.truncated);
    }
    else if (header[0] == 'B' && (length == 1 || header[1] == 'M'))
    {
        if (length == 1)
            return FormatProbeResult(F.unknown, S.truncated);
        format = F.bmp;
    }
    else if (header[0] == 'P' && (length == 1 || (header[1] >= '1' && header[1] <= '7')))
    {
        if (length == 1)
            return FormatProbeResult(F.unknown, S.truncated);
        format = F.netpbm;
    }
    else if (header[0] == 'q')
    {
        enum signature = "qoif";
        const lengthToMatch = length < signature.length ? length : signature.length;
        if (header[0 .. lengthToMatch] != cast(const(ubyte)[])signature[0 .. lengthToMatch])
            return FormatProbeResult.init;
        if (length < signature.length)
            return FormatProbeResult(F.unknown, S.truncated);
        format = F.qoi;
    }
    else if (header[0] == 'G')
    {
        enum gif87 = "GIF87a";
        enum gif89 = "GIF89a";
        const lengthToMatch = length < gif89.length ? length : gif89.length;
        if (header[0 .. lengthToMatch] != cast(const(ubyte)[])gif87[0 .. lengthToMatch]
            && header[0 .. lengthToMatch] != cast(const(ubyte)[])gif89[0 .. lengthToMatch])
            return FormatProbeResult.init;
        if (length < gif89.length)
            return FormatProbeResult(F.unknown, S.truncated);
        format = F.gif;
    }
    else if (header[0] == 0 || header[0] == 'i')
    {
        static immutable ubyte[4] ico = [0, 0, 1, 0];
        static immutable ubyte[4] icns = ['i', 'c', 'n', 's'];
        const signature = header[0] == 0 ? ico[] : icns[];
        const matched = length < signature.length ? length : signature.length;
        if (header[0 .. matched] != signature[0 .. matched])
            return FormatProbeResult.init;
        if (length < signature.length)
            return FormatProbeResult(F.unknown, S.truncated);
        format = header[0] == 0 ? F.ico : F.icns;
    }
    else if (header[0] == 'R')
    {
        enum riffMagic = "RIFF";
        enum webpMagic = "WEBP";
        const riffBytes = length < 4 ? length : 4;
        if (header[0 .. riffBytes] != cast(const(ubyte)[])riffMagic[0 .. riffBytes])
            return FormatProbeResult.init;
        if (length <= 8)
            return FormatProbeResult(F.unknown, S.truncated);
        const webpBytes = length - 8 < 4 ? length - 8 : 4;
        if (header[8 .. 8 + webpBytes] != cast(const(ubyte)[])webpMagic[0 .. webpBytes])
            return FormatProbeResult.init;
        if (webpBytes < 4)
            return FormatProbeResult(F.unknown, S.truncated);
        format = F.webp;
    }
    else if (header[0] == 'I' || header[0] == 'M')
    {
        if (length == 1)
            return FormatProbeResult(F.unknown, S.truncated);
        if (header[0] != header[1])
            return FormatProbeResult.init;
        const little = header[0] == 'I';
        const versionLowByte = little ? 2 : 3;
        const versionHighByte = little ? 3 : 2;
        if (length == 2)
            return FormatProbeResult(F.unknown, S.truncated);
        if (length == 3)
        {
            const matches = little ? header[2] == 42 || header[2] == 43 : header[2] == 0;
            return matches ? FormatProbeResult(F.unknown, S.truncated)
                : FormatProbeResult.init;
        }
        if (header[versionHighByte] != 0
            || (header[versionLowByte] != 42 && header[versionLowByte] != 43))
            return FormatProbeResult.init;

        const big = header[versionLowByte] == 43;
        format = big ? F.bigTiff : F.tiff;
        if (length < 8)
            return FormatProbeResult(format, S.truncated);
        if (big)
        {
            if (header[little ? 4 : 5] != 8 || header[little ? 5 : 4] != 0
                || header[6] != 0 || header[7] != 0)
                return FormatProbeResult(format, S.malformed);
            if (length < 16)
                return FormatProbeResult(format, S.truncated);
        }

        ulong firstIfd;
        const offsetBytes = big ? header[8 .. 16] : header[4 .. 8];
        foreach (i; 0 .. offsetBytes.length)
        {
            const index = little ? offsetBytes.length - 1 - i : i;
            firstIfd = (firstIfd << 8) | offsetBytes[index];
        }
        if (firstIfd < (big ? 16 : 8))
            return FormatProbeResult(format, S.malformed);
    }
    else
        return FormatProbeResult.init;

    return FormatProbeResult(format, formatCapabilities(format, direction).available
        ? S.recognized : S.unavailable);
}

@safe unittest
{
    import transport : MemorySource;

    alias S = FormatProbeStatus;
    alias F = ImageFormat;

    static immutable ubyte[][] prefixes = [
        [73, 73, 42, 0, 8, 0, 0, 0],
        [77, 77, 0, 42, 0, 0, 0, 8],
        [73, 73, 43, 0, 8, 0, 0, 0, 16, 0, 0, 0, 0, 0, 0, 0],
        [77, 77, 0, 43, 0, 8, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0],
        [0xff, 0xd8, 0xff],
        [137, 80, 78, 71, 13, 10, 26, 10],
    ];
    static immutable formats = [F.tiff, F.tiff, F.bigTiff, F.bigTiff, F.jpeg, F.png];
    foreach (i, prefix; prefixes)
    {
        foreach (direction; [ImageIODirection.read, ImageIODirection.write])
            assert(probeImageFormat(new MemorySource(prefix), direction)
                == FormatProbeResult(formats[i], formatCapabilities(formats[i], direction).available
                    ? S.recognized : S.unavailable));
        foreach (length; 1 .. prefix.length)
        {
            const result = probeImageFormat(new MemorySource(prefix[0 .. length]));
            assert(result.status == S.truncated);
            const identityBytes = formats[i] == F.jpeg ? 2 : 4;
            assert(result.format == (length < identityBytes ? F.unknown : formats[i]));
        }
    }

    assert(probeImageFormat(new MemorySource(null)) == FormatProbeResult.init);
    assert(probeImageFormat(new MemorySource([1, 2])) == FormatProbeResult.init);
    assert(probeImageFormat(new MemorySource([73, 73, 0])) == FormatProbeResult.init);
    assert(probeImageFormat(new MemorySource([137, 80, 99])) == FormatProbeResult.init);
    assert(probeImageFormat(new MemorySource([0xff, 0xd8, 0])) ==
        FormatProbeResult(F.jpeg, S.malformed));
    assert(probeImageFormat(new MemorySource([137, 80, 78, 71, 10])) ==
        FormatProbeResult(F.png, S.malformed));
    assert(probeImageFormat(new MemorySource([73, 73, 42, 0, 7, 0, 0, 0])) ==
        FormatProbeResult(F.tiff, S.malformed));
    assert(probeImageFormat(new MemorySource([77, 77, 0, 43, 0, 4, 0, 0])) ==
        FormatProbeResult(F.bigTiff, S.malformed));
    assert(probeImageFormat(new MemorySource(
        [73, 73, 43, 0, 8, 0, 0, 0, 15, 0, 0, 0, 0, 0, 0, 0])) ==
        FormatProbeResult(F.bigTiff, S.malformed));
    assert(probeImageFormat(null) == FormatProbeResult(F.unknown, S.sourceFailure));
}

@safe unittest
{
    import transport : ByteRange, MemorySource, ReadFailure, ReadResult, SourceInfo;

    class PrefixSource : MemorySource
    {
        static immutable ubyte[] data = [77, 77, 0, 43, 0, 8, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 16, 1, 2, 3, 4, 5, 6, 7, 8];
        ulong failureOffset = ulong.max;
        size_t requests;

        this()
        {
            super(data);
        }

        override SourceInfo sourceInfo() const { assert(0, "metadata request"); }

        override ReadResult read(ByteRange range, scope ubyte[] destination,
            ReadLimits limits)
        {
            assert(0, "unexpected exact-range read");
        }

        override ReadResult readSome(ulong offset, scope ubyte[] destination,
            ReadLimits limits)
        {
            assert(requests < 2 && offset == requests * 8);
            assert(destination.length == 8 && limits.maximumBytes == 8);
            ++requests;
            if (offset == failureOffset)
                return ReadResult.failure(ReadFailure(ReadError.sourceFailure));
            return super.readSome(offset, destination, limits);
        }
    }

    auto source = new PrefixSource;
    assert(probeImageFormat(source).status == (tiffEnabled
        ? FormatProbeStatus.recognized : FormatProbeStatus.unavailable));
    assert(source.requests == 2);
    source.requests = 0;
    source.failureOffset = 8;
    assert(probeImageFormat(source) ==
        FormatProbeResult(ImageFormat.bigTiff, FormatProbeStatus.sourceFailure));
    assert(source.requests == 2);
    source.requests = 0;
    source.failureOffset = 0;
    assert(probeImageFormat(source) ==
        FormatProbeResult(ImageFormat.unknown, FormatProbeStatus.sourceFailure));
    assert(source.requests == 1);
}

static if (tiffEnabled && pngEnabled && jpegEnabled)
@safe unittest
{
    import std.algorithm.searching : canFind;
    import imageio : formatCapabilities;
    import imageio.tiff : detectFormat, LegacyFormat = ImageFormat;
    import transport : MemorySource;

    static assert(is(LegacyFormat == ImageFormat));
    static assert(cast(ubyte) ImageFormat.tiff == 1);
    auto legacyBigTiff = detectFormat(new MemorySource(
        [73, 73, 43, 0, 8, 0, 0, 0, 16, 0, 0, 0, 0, 0, 0, 0]));
    assert(legacyBigTiff.ok && legacyBigTiff.format == LegacyFormat.tiff);

    alias F = ImageFormat;
    alias D = ImageIODirection;

    static assert(!FormatCapabilities.init.available);
    static assert(!formatCapabilities(F.unknown, D.read).available);
    static assert(!formatCapabilities(F.png, cast(D) 255).available);
    assert(probeImageFormat(new MemorySource(pngSignature[]), cast(D) 255) ==
        FormatProbeResult(F.png, FormatProbeStatus.unavailable));
    foreach (format; [F.tiff, F.bigTiff, F.jpeg, F.png])
    {
        const reading = formatCapabilities(format, D.read);
        const writing = formatCapabilities(format, D.write);
        assert(reading.available && reading.bitDepths.canFind(8));
        assert(writing.available && writing.bitDepths.canFind(8));
        assert(writing.byteAccess == FormatByteAccess.byteSink);
        assert(writing.hasMaximumOutputBytesOption);
    }

    const tiff = formatCapabilities(F.tiff, D.read);
    assert(tiff.supports(V.tiffStrips) && tiff.supports(V.tiffTiles));
    assert(tiff.regionAccess == FormatRegionAccess.tiffBlocks);
    assert(tiff.byteAccess == FormatByteAccess.rangedSource);
    assert(tiff.metadata.canFind(M.subIfdPresence) && !tiff.supports(V.tiffSubIfdTraversal));
    assert(!formatCapabilities(F.tiff, D.write).supports(V.tiffTiles));

    const bigTiff = formatCapabilities(F.bigTiff, D.write);
    assert(bigTiff.profiles[0].tiffEncodings == [E.uncompressed]);
    assert(bigTiff.profiles[1].tiffEncodings.canFind(E.baselineJpeg));

    foreach (direction; [D.read, D.write])
    {
        const jpeg = formatCapabilities(F.jpeg, direction);
        assert(jpeg.supports(V.jpegBaseline));
        assert(!jpeg.supports(V.jpegProgressive) && !jpeg.supports(V.jpegCmyk));
        assert(jpeg.defaultMaximumPixels == JpegLimits.init.maxPixels);
        const png = formatCapabilities(F.png, direction);
        assert(png.supports(V.pngNonInterlaced));
        assert(!png.supports(V.pngAdam7) && png.supports(V.pngAnimation));
        assert(png.layouts.canFind(L.paletteIndices));
    }

    assert(formatCapabilities(F.jpeg, D.read).regionAccess == FormatRegionAccess.jpegSequential);
    assert(formatCapabilities(F.png, D.read).regionAccess == FormatRegionAccess.none);
    assert(formatCapabilities(F.png, D.read).defaultMaximumPixels == pngDefaultMaximumPixels);
}
