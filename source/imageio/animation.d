/** Animation sequence inspection and raw frame I/O.
    Frame rectangles refer to a canvas. Decoded samples always describe one
    uncomposited frame. TIFF directory and resolution navigation belongs to
    the TIFF APIs.
 */
module imageio.animation;

import imageio.core.selection : pngEnabled;
import imageio.format : FormatProbeStatus, ImageFormat, probeImageBytes;
import imageio.io : ImageReadError, ImageWriteError, ImageWriteOptions, ImageWriteResult,
    MetadataDisposition, MetadataPolicy, writeAtomically;
import imageio.read : ImageReadCost, ImageReadLimits, ImageWindow;
import imageio.region : ImageRegion;
import transport : ByteSink;

/// Pixel storage within a raw frame rectangle.
enum AnimationPixelFormat : ubyte { rgba8, indexed8 }

/// Operations for the consumer to perform after displaying a frame.
enum AnimationDisposal : ubyte { keep, background, previous, unspecified }

/// Operations for the consumer to perform before displaying a frame.
enum AnimationBlend : ubyte { source, over }

/// Interpretation of the source loop count.
enum AnimationLoopKind : ubyte { unspecified, playCount, repeatCount }

struct AnimationLoop
{
    AnimationLoopKind kind;
    uint count; /// Zero means indefinite looping when explicitly declared.
}

struct AnimationDelay
{
    ushort numerator;
    ushort denominator; /// APNG zero denotes 100, stored here as declared.

    /// Effective time base of the delay in seconds.
    @property ushort ticksPerSecond() const @safe pure nothrow @nogc
    {
        return denominator == 0 ? 100 : denominator;
    }
}

struct AnimationFrameControl
{
    ImageWindow rectangle;
    AnimationDelay delay;
    AnimationDisposal disposal;
    AnimationBlend blend;
}

/// Straight RGBA entries. An indexed frame uses the active table of that frame.
struct AnimationPalette
{
    ubyte[4][256] entries;
    ushort length;
}

/// Sequence framing from the encoded bytes.
struct AnimationInspection
{
    ImageReadError error = ImageReadError.unsupportedFormat;
    ImageFormat format;
    uint width, height;
    size_t frameCount;
    AnimationLoop loop;
    AnimationPixelFormat pixels;
    bool separateDefaultImage; /// APNG has an IDAT poster outside the sequence.
    int backgroundIndex = -1;  /// GIF logical-screen background index, when supplied.
    ubyte[3] backgroundRgb;    /// GIF global colour for a known background index.

    @property bool complete() const @safe pure nothrow @nogc
    {
        return error == ImageReadError.none;
    }
}

/// A selected frame's layout and native palette. Owns all returned metadata.
struct AnimationFrameInspection
{
    AnimationInspection sequence;
    AnimationFrameControl control;
    AnimationPalette palette;
    bool interlaced; /// GIF row interlace declaration.

    @property bool complete() const @safe pure nothrow @nogc
    {
        return sequence.complete;
    }
}

struct AnimationReadLimits
{
    ImageReadLimits image; /// Encoded slice and selected-frame budgets.
    size_t maximumFrames = 4096;
}

struct AnimationFrameOutcome
{
    AnimationFrameInspection inspection;
    ImageRegion region;
    ImageReadCost cost;

    @property ImageReadError error() const @safe pure nothrow @nogc
    {
        return inspection.sequence.error;
    }

    @property bool complete() const @safe pure nothrow @nogc
    {
        return inspection.complete;
    }
}

/// Inspect the animation container without decoding pixels or retaining a frame table.
AnimationInspection inspectAnimation(scope const(ubyte)[] encoded,
    AnimationReadLimits limits = AnimationReadLimits.init) @safe
{
    return inspectSequence(encoded, false, 0, limits).sequence;
}

/// Inspect the raw frame at the zero-based animation index.
AnimationFrameInspection inspectAnimationFrame(scope const(ubyte)[] encoded, size_t index,
    AnimationReadLimits limits = AnimationReadLimits.init) @safe
{
    return inspectSequence(encoded, true, index, limits);
}

private AnimationFrameInspection inspectSequence(scope const(ubyte)[] encoded, bool selectFrame,
    size_t index, AnimationReadLimits limits) @safe
{
    const probe = probeImageBytes(encoded);
    if (encoded.length > limits.image.maximumEncodedBytes)
        return animationFailure(ImageReadError.sizeLimit, probe.format);
    if (probe.format == ImageFormat.gif)
    {
        import imageio.formats.gif.animation : inspectGif;
        return inspectGif(encoded, selectFrame, index, limits.maximumFrames);
    }
    static if (pngEnabled)
        if (probe.format == ImageFormat.png && probe.status == FormatProbeStatus.recognized)
        {
            import imageio.formats.png.animation : scanApng, ApngFrameRange;
            ApngFrameRange data;
            return scanApng(encoded, selectFrame, index, limits.maximumFrames, data);
        }
    return animationFailure(animationProbeError(probe.status), probe.format);
}

/// Read one owned native frame. Composition is the consumer's choice.
AnimationFrameOutcome readAnimationFrame(scope const(ubyte)[] encoded, size_t index,
    AnimationReadLimits limits = AnimationReadLimits.init) @safe
{
    const probe = probeImageBytes(encoded);
    if (encoded.length > limits.image.maximumEncodedBytes)
        return AnimationFrameOutcome(animationFailure(ImageReadError.sizeLimit, probe.format));
    static if (pngEnabled)
        if (probe.format == ImageFormat.png && probe.status == FormatProbeStatus.recognized)
        {
            import imageio.formats.png.animation : readApngFrame;
            return readApngFrame(encoded, index, limits);
        }
    return AnimationFrameOutcome(animationFailure(animationProbeError(probe.status), probe.format));
}

private ImageReadError animationProbeError(FormatProbeStatus status) @safe pure nothrow @nogc
{
    if (status == FormatProbeStatus.truncated)
        return ImageReadError.truncatedInput;
    if (status == FormatProbeStatus.malformed)
        return ImageReadError.malformedInput;
    return ImageReadError.unsupportedFormat;
}

package(imageio) AnimationFrameInspection animationFailure(ImageReadError error,
    ImageFormat format) @safe pure nothrow @nogc
{
    AnimationFrameInspection result;
    result.sequence.error = error;
    result.sequence.format = format;
    return result;
}

struct AnimationEncodeRequest
{
    ImageFormat format;
    uint width, height;
    uint frameCount;
    uint playCount; /// Zero means indefinite playback.
    AnimationPixelFormat pixels;
    AnimationPalette palette; /// APNG uses one global table for indexed sequences.
}

struct AnimationFrameInput
{
    AnimationFrameControl control;
    const(ubyte)[] data;
    size_t rowStride;
}

/** Supplies a frame for the duration of its encode. The writer invokes the
    provider once for each index in ascending order and retains no rows
    between calls. A reusable frame buffer may back consecutive results.
 */
alias AnimationFrameProvider = AnimationFrameInput delegate(size_t index) @safe;

struct AnimationWriteOptions
{
    ImageWriteOptions sharedOptions;
    size_t maximumFrames = 4096;
    bool hasUnmappedMetadata;
}

/// Encode to a sink. A later source or sink failure can leave an accepted prefix.
ImageWriteResult writeAnimation(ByteSink sink, in AnimationEncodeRequest request,
    scope AnimationFrameProvider provider, AnimationWriteOptions options = AnimationWriteOptions.init) @safe
{
    if (request.format != ImageFormat.png || !pngEnabled)
        return ImageWriteResult(ImageWriteError.unsupportedFormat);
    if (sink is null)
        return ImageWriteResult(ImageWriteError.sinkFailure);
    if (provider is null)
        return ImageWriteResult(ImageWriteError.sourceFailure);
    if (options.hasUnmappedMetadata && options.sharedOptions.metadata == MetadataPolicy.rejectLoss)
        return ImageWriteResult(ImageWriteError.metadataRejected);

    static if (pngEnabled)
    {
        import imageio.formats.png.animation : writeApng;
        auto result = writeApng(sink, request, provider, options);
        if (result.complete && options.hasUnmappedMetadata)
            result.metadata = MetadataDisposition.discarded;
        return result;
    }
    else
        return ImageWriteResult(ImageWriteError.unsupportedFormat);
}

/// Publish the completed animation through the shared atomic file writer.
ImageWriteResult writeAnimationFile(string path, in AnimationEncodeRequest request,
    scope AnimationFrameProvider provider, AnimationWriteOptions options = AnimationWriteOptions.init) @safe
{
    if (request.format != ImageFormat.png || !pngEnabled)
        return ImageWriteResult(ImageWriteError.unsupportedFormat);
    return writeAtomically(path, (ByteSink sink) @safe {
        return writeAnimation(sink, request, provider, options);
    });
}
