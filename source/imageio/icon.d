/** ICO and ICNS represent a set of alternate icons. Entry indices are
    directory or chunk positions. Each read selects one owned representation.
 */
module imageio.icon;

import imageio.core.selection : iconsEnabled;
import imageio.format : FormatProbeStatus, ImageFormat, ImageIODirection, formatCapabilities,
    probeImageBytes;
import imageio.io : ImageReadError, ImageWriteError, ImageWriteOptions, ImageWriteResult,
    MetadataDisposition, MetadataPolicy, writeAtomically;
import imageio.read : ImageReadCost, ImageReadLimits;
import imageio.region : ImageRegion;
import transport : ByteSink;

/// An embedded icon payload. Unsupported ICNS chunks still occupy an index.
enum IconPayload : ubyte { unsupported, png, dib4, dib8, dib32 }

/// Framing and payload status of one entry.
struct IconRepresentation
{
    size_t index;
    uint width, height;         /// Stored pixel dimensions.
    ubyte scale = 1;            /// ICNS pixel-to-point scale. ICO uses one.
    ushort bitsPerPixel;        /// Declared or supported stored pixel width.
    uint typeCode;              /// Big-endian ICNS four-character type. Zero for ICO.
    size_t offset, length;      /// Entry payload bytes in the original slice.
    IconPayload payload;
    ImageReadError error = ImageReadError.unsupportedRepresentation;
}

struct IconReadLimits
{
    ImageReadLimits image;
    size_t maximumEntries = 1024;
}

struct IconInspection
{
    ImageReadError error = ImageReadError.unsupportedFormat;
    ImageFormat format;
    IconRepresentation[] entries; /// Owned directory metadata in file order.

    @property bool complete() const @safe pure nothrow @nogc
    {
        return error == ImageReadError.none;
    }
}

struct IconRepresentationOutcome
{
    ImageReadError error = ImageReadError.unsupportedFormat;
    IconRepresentation entry;
    ImageRegion region;
    ubyte[] paletteRgb;        /// Native palette as RGB triples for indexed DIBs.
    ubyte[] andMask;           /// DIB mask, top-down and MSB-first with compact rows.
    size_t maskRowStrideBytes; /// Distance in bytes between returned mask rows.
    ImageReadCost cost;       /// Selected payload decode. Directory validation is separate.

    @property bool complete() const @safe pure nothrow @nogc
    {
        return error == ImageReadError.none;
    }
}

/** Inspect framing and classify every entry, including unsupported ones.
    An entry reports its error separately from the directory status.
 */
IconInspection inspectIcon(scope const(ubyte)[] encoded, IconReadLimits limits = IconReadLimits.init)
@safe
{
    const probe = probeImageBytes(encoded);
    if (encoded.length > limits.image.maximumEncodedBytes)
        return IconInspection(ImageReadError.sizeLimit, probe.format);
    static if (iconsEnabled)
        if ((probe.format == ImageFormat.ico || probe.format == ImageFormat.icns)
            && probe.status == FormatProbeStatus.recognized)
        {
            import imageio.formats.icon.container : scanIcon;
            return scanIcon(probe.format, encoded, limits);
        }
    return IconInspection(probe.status == FormatProbeStatus.truncated
        ? ImageReadError.truncatedInput : ImageReadError.unsupportedFormat, probe.format);
}

/// Read one representation by its zero-based entry index.
IconRepresentationOutcome readIconRepresentation(scope const(ubyte)[] encoded, size_t index,
    IconReadLimits limits = IconReadLimits.init) @safe
{
    auto inspection = inspectIcon(encoded, limits);
    if (!inspection.complete)
        return IconRepresentationOutcome(inspection.error);
    if (index >= inspection.entries.length)
        return IconRepresentationOutcome(ImageReadError.invalidRepresentation);
    const entry = inspection.entries[index];
    if (entry.error != ImageReadError.none)
        return IconRepresentationOutcome(entry.error, entry);

    static if (iconsEnabled)
    {
        import imageio.formats.icon.container : decodeIconEntry;
        // Directory storage remains live while its selected entry is decoded.
        limits.image.maximumScratchBytes -= inspection.entries.length * IconRepresentation.sizeof;
        return decodeIconEntry(entry, encoded[entry.offset .. entry.offset + entry.length], limits.image);
    }
    else
        return IconRepresentationOutcome(ImageReadError.unsupportedFormat);
}

/** Input for one icon entry.
    PNG entries carry a complete encoded PNG, preserving its bytes.
    DIB entries carry native packed indices or RGB(A) rows, an explicit
    top-down compact AND mask, and an RGB palette for indexed layouts.
 */
struct IconWriteEntry
{
    IconPayload payload;
    uint width, height;
    const(ubyte)[] bytes;
    ubyte scale = 1;
    size_t rowStride;
    const(ubyte)[] paletteRgb;
    const(ubyte)[] andMask;
    bool useAlpha; /// DIB32 takes RGBA and needs at least one nonzero alpha. Otherwise RGB.
}

struct IconWriteOptions
{
    ImageWriteOptions sharedOptions;
    size_t maximumEntries = 1024;
    bool hasUnmappedMetadata; /// The caller omitted source entries or technical metadata.
}

/// Write an explicitly ordered set of representations to a sink.
ImageWriteResult writeIcon(ByteSink sink, ImageFormat format, scope const(IconWriteEntry)[] entries,
    IconWriteOptions options = IconWriteOptions.init) @safe
{
    if (!iconWritable(format))
        return ImageWriteResult(ImageWriteError.unsupportedFormat);
    if (sink is null)
        return ImageWriteResult(ImageWriteError.sinkFailure);
    if (options.hasUnmappedMetadata && options.sharedOptions.metadata == MetadataPolicy.rejectLoss)
        return ImageWriteResult(ImageWriteError.metadataRejected);

    static if (iconsEnabled)
    {
        import imageio.formats.icon.container : encodeIcon;
        auto result = encodeIcon(sink, format, entries, options);
        if (result.complete && options.hasUnmappedMetadata)
            result.metadata = MetadataDisposition.discarded;
        return result;
    }
    else
        return ImageWriteResult(ImageWriteError.unsupportedFormat);
}

private bool iconWritable(ImageFormat format) @safe pure nothrow @nogc
{
    return (format == ImageFormat.ico || format == ImageFormat.icns)
        && formatCapabilities(format, ImageIODirection.write).available;
}

/// Publish a completed icon through the common atomic file writer.
ImageWriteResult writeIconFile(string path, ImageFormat format, scope const(IconWriteEntry)[] entries,
    IconWriteOptions options = IconWriteOptions.init) @safe
{
    if (!iconWritable(format))
        return ImageWriteResult(ImageWriteError.unsupportedFormat);
    return writeAtomically(path, (ByteSink sink) @safe {
        return writeIcon(sink, format, entries, options);
    });
}
