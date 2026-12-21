/**
 * Format-neutral image-I/O source, sink and write-result contracts.
 *
 * Format modules own encoded representation and metadata policy. Transport
 * owns byte movement; this module records the image boundary outcome without
 * hiding short writes or metadata loss.
 */
module imageio.io;

import std.file : remove, rename;
import std.path : buildPath, dirName, baseName;
import std.process : thisProcessID;
import std.conv : to;
import std.stdio : File;
import core.atomic : atomicOp;
import transport : ByteSink, WriteError, WriteFailure, WriteLimits,
    WriteResult, WriteValue;

/** Why a writer did not produce a complete encoded resource. */
enum ImageWriteError : ubyte
{
    none,
    unsupportedFormat,
    unsupportedRepresentation,
    invalidDimensions,
    metadataRejected,
    sourceFailure,
    sinkFailure,
    truncatedInput,
    outputLimitExceeded
}

/** Formats available through the bounded format-neutral writer entry point. */
enum ImageWriteFormat : ubyte { tiff }

/** Native interleaved input shared by the first format-neutral writer slice. */
struct ImageWriteRequest
{
    ImageWriteFormat format;
    uint width;
    uint height;
    ubyte channels;
    ubyte sampleBytes;
    uint rowsPerStrip;
    const(ubyte)[] source;
    size_t rowStride;
}

enum ImageReadError : ubyte
{
    none,
    unsupportedFormat,
    malformedInput,
    truncatedInput,
    checksumFailure,
    unsupportedRepresentation,
    sizeLimit,
    sourceFailure,
    codecFailure,
    invalidRegion,
    unsupportedSourceMode,
    invalidFrame,
    invalidRepresentation
}

struct ImageReadResult
{
    ImageReadError error = ImageReadError.none;
    size_t bytesProduced;
    @property bool complete() const @safe pure nothrow @nogc
    { return error == ImageReadError.none; }
}

/** Explicit policy for metadata that cannot be represented by the target. */
enum MetadataPolicy : ubyte
{
    rejectLoss,
    allowLoss
}

/** How the writer handled source metadata. */
enum MetadataDisposition : ubyte
{
    notApplicable,
    preserved,
    partiallyPreserved,
    discarded
}

/** Outcome of an encoding attempt, including a possible partial sink write. */
struct ImageWriteResult
{
    ImageWriteError error = ImageWriteError.none;
    size_t bytesWritten;
    MetadataDisposition metadata = MetadataDisposition.notApplicable;

    @property bool complete() const @safe pure nothrow @nogc
    {
        return error == ImageWriteError.none;
    }
}

/** Options shared by format-specific encoders. */
struct ImageWriteOptions
{
    MetadataPolicy metadata = MetadataPolicy.rejectLoss;
    size_t maximumOutputBytes = size_t.max;
    /// Budget for variable encoder scratch distinct from the encoded output.
    size_t maximumScratchBytes = size_t.max;
}

private shared size_t temporarySequence;

private string temporaryPath(string path) @safe
{
    auto directory = dirName(path);
    auto sequence = atomicOp!"+="(temporarySequence, 1);
    return buildPath(directory, "." ~ baseName(path)
        ~ ".imageio-" ~ thisProcessID.to!string ~ "-"
        ~ sequence.to!string ~ ".tmp");
}

// Keep the exclusively opened handle through encoding and propagate close
// errors before publishing. The transport FileSink opens lazily by path
// and its close() does not report errors.
private final class StagedFileSink : ByteSink
{
    private File file;

    this(string path) @safe
    {
        file.open(path, "wbx");
    }

    override WriteResult write(scope const(ubyte)[] source,
        WriteLimits limits = WriteLimits.init) @safe
    {
        if (source.length > limits.maximumBytes)
            return WriteResult.failure(WriteFailure(WriteError.limitExceeded));
        if (!file.isOpen)
            return WriteResult.failure(WriteFailure(WriteError.destinationFailure));
        try writeBytes(source);
        catch (Exception)
            return WriteResult.failure(WriteFailure(WriteError.destinationFailure));
        return WriteResult.success(WriteValue(source.length));
    }

    private void writeBytes(scope const(ubyte)[] source) @trusted
    {
        // The sink owns the open File. rawWrite uses the slice only for
        // this call. On Windows Phobos also sets the descriptor mode.
        file.rawWrite(source);
    }

    void close() @safe
    {
        file.close();
    }
}

/**
 * Run an already validated encoder against a same-directory temporary file and
 * publish it only after the encoder and close both succeed.  The encoder must
 * not retain the sink after returning.
 *
 * The temporary file is created exclusively. A collision, close error or
 * rename error is reported as a sink failure. Atomic replacement depends on
 * the filesystem's same-directory rename semantics. The destination directory
 * must be under the caller's control. Durability requires separate storage
 * synchronization.
 */
ImageWriteResult writeAtomically(string path,
    scope ImageWriteResult delegate(ByteSink sink) @safe encoder)
@safe
{
    if (path.length == 0 || encoder is null)
        return ImageWriteResult(ImageWriteError.invalidDimensions);

    return writeStaged(path, temporaryPath(path), encoder);
}

private ImageWriteResult writeStaged(string path, string temporary,
    scope ImageWriteResult delegate(ByteSink sink) @safe encoder) @safe
{
    bool ownsTemporary;
    scope (exit)
        if (ownsTemporary) discardStagedFile(temporary);

    ImageWriteResult result;
    try
    {
        auto sink = new StagedFileSink(temporary);
        ownsTemporary = true;
        try result = encoder(sink);
        finally
        {
            sink.close();
        }
        if (result.complete)
        {
            rename(temporary, path);
            ownsTemporary = false;
        }
        return result;
    }
    catch (Exception)
    {
        return ImageWriteResult(ImageWriteError.sinkFailure, result.bytesWritten);
    }
}

private void discardStagedFile(string path) @safe nothrow
{
    try remove(path);
    catch (Exception) { }
}

/** Map a transport sink failure without hiding the bytes already accepted. */
ImageWriteResult mapSinkFailure(size_t bytesWritten, WriteError error)
@safe pure nothrow @nogc
{
    return ImageWriteResult(ImageWriteError.sinkFailure, bytesWritten,
        MetadataDisposition.notApplicable);
}

// Row geometry has already been checked to be nonempty.
package(imageio) ImageWriteError checkSourceRows(uint height, ulong rowBytes,
    scope const(ubyte)[] pixels, size_t stride) @safe pure nothrow @nogc
{
    if (rowBytes > stride)
        return ImageWriteError.invalidDimensions;
    if (rowBytes > pixels.length || height - 1 > (pixels.length - rowBytes) / stride)
        return ImageWriteError.truncatedInput;
    return ImageWriteError.none;
}

package(imageio) ImageWriteResult writeEncodedBuffer(ByteSink sink,
    scope const(ubyte)[] output) @safe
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

package(imageio) struct EncodedSink
{
    ByteSink sink;
    size_t limit;
    ImageWriteResult result;

    bool put(scope const(ubyte)[] bytes) @safe
    {
        if (bytes.length > limit - result.bytesWritten)
        {
            result.error = ImageWriteError.outputLimitExceeded;
            return false;
        }
        const write = writeEncodedBuffer(sink, bytes);
        result.bytesWritten += write.bytesWritten;
        result.error = write.error;
        return result.complete;
    }
}

static assert(ImageWriteResult.init.complete);

version (unittest)
{
    @system unittest
    {
        import core.sync.semaphore : Semaphore;
        import core.thread : Thread;
        import core.time : seconds;
        import std.file : dirEntries, exists, mkdir, readText, rmdir, SpanMode,
            tempDir, write;
        import std.range : walkLength;

        auto directory = temporaryPath(buildPath(tempDir(), "imageio-writer-test"));
        mkdir(directory);
        scope (exit) rmdir(directory);
        auto target = buildPath(directory, "target");
        auto otherTarget = buildPath(directory, "zweites Bild – Höhen");
        scope (exit)
        {
            if (exists(target)) remove(target);
            if (exists(otherTarget)) remove(otherTarget);
        }

        // Start the second publication while the first has staged data.
        foreach (destination; [target, otherTarget])
        {
            auto staged = new Semaphore;
            auto published = new Semaphore;
            ImageWriteResult result;
            auto first = new Thread({
                // Semaphore operations synchronize the two test threads.
                result = writeAtomically(target, (ByteSink sink) @trusted {
                    assert(sink.write(cast(const(ubyte)[]) "first ").hasValue);
                    staged.notify();
                    assert(published.wait(10.seconds));
                    assert(sink.write(cast(const(ubyte)[]) "writer").hasValue);
                    return ImageWriteResult(ImageWriteError.none, 12);
                });
            });
            first.start();
            {
                scope (exit)
                {
                    published.notify();
                    first.join();
                }
                assert(staged.wait(10.seconds));
                auto second = writeAtomically(destination, (ByteSink sink) @safe {
                    assert(sink.write(cast(const(ubyte)[]) "second").hasValue);
                    return ImageWriteResult(ImageWriteError.none, 6);
                });
                assert(second.complete && readText(destination) == "second");
            }
            assert(result.complete && readText(target) == "first writer");
        }
        assert(readText(otherTarget) == "second");

        auto occupied = temporaryPath(target);
        write(occupied, "other invocation");
        scope (exit) remove(occupied);
        bool encoded;
        auto collision = writeStaged(target, occupied, (ByteSink sink) @safe {
            encoded = true;
            return ImageWriteResult(ImageWriteError.none);
        });
        assert(collision.error == ImageWriteError.sinkFailure);
        assert(!encoded);
        assert(readText(occupied) == "other invocation");
        assert(readText(target) == "first writer");

        version (Posix)
        {
            import std.file : isSymlink, symlink;
            auto link = temporaryPath(target);
            symlink(occupied, link);
            scope (exit) remove(link);
            auto linkCollision = writeStaged(target, link, (ByteSink sink) @safe {
                encoded = true;
                return ImageWriteResult(ImageWriteError.none);
            });
            assert(linkCollision.error == ImageWriteError.sinkFailure);
            assert(!encoded && isSymlink(link));
            assert(readText(occupied) == "other invocation");
        }

        auto incomplete = writeAtomically(target, (ByteSink sink) @safe {
            assert(sink.write(cast(const(ubyte)[]) "partial").hasValue);
            return ImageWriteResult(ImageWriteError.truncatedInput, 7);
        });
        assert(incomplete.error == ImageWriteError.truncatedInput);
        assert(incomplete.bytesWritten == 7);
        assert(readText(target) == "first writer");

        auto thrown = writeAtomically(target, delegate ImageWriteResult(ByteSink sink) @safe {
            assert(sink.write(cast(const(ubyte)[]) "partial").hasValue);
            throw new Exception("injected encoder exception");
        });
        assert(thrown.error == ImageWriteError.sinkFailure);
        assert(readText(target) == "first writer");

        auto blocked = buildPath(directory, "directory-target");
        mkdir(blocked);
        scope (exit) rmdir(blocked);
        auto renameFailure = writeAtomically(blocked, (ByteSink sink) @safe {
            assert(sink.write(cast(const(ubyte)[]) "data").hasValue);
            return ImageWriteResult(ImageWriteError.none, 4);
        });
        assert(renameFailure.error == ImageWriteError.sinkFailure);
        assert(renameFailure.bytesWritten == 4);
        version (Posix) enum expectedEntries = 5;
        else enum expectedEntries = 4;
        assert(dirEntries(directory, SpanMode.shallow).walkLength == expectedEntries);
    }

    version (linux)
    @safe unittest
    {
        import std.file : exists, mkdir, readText, rmdir, tempDir, write;

        if (!exists("/dev/full"))
            return;
        auto directory = temporaryPath(buildPath(tempDir(), "imageio-full-test"));
        mkdir(directory);
        scope (exit) rmdir(directory);
        auto target = buildPath(directory, "target");
        auto staged = temporaryPath(target);
        write(target, "original");
        scope (exit) remove(target);

        foreach (length; [1, 64 * 1024])
        {
            auto result = writeStaged(target, staged, (ByteSink sink) @safe {
                // Replace just the handle to inject a real stdio error.
                // The path owned by writeStaged remains a regular temp file.
                auto fileSink = cast(StagedFileSink) sink;
                fileSink.close();
                fileSink.file.open("/dev/full", "wb");
                auto written = sink.write(new ubyte[length]);
                if (length == 1)
                {
                    assert(written.hasValue, "small write should be buffered");
                    return ImageWriteResult(ImageWriteError.none, 1);
                }
                assert(written.hasError, "large write should fail before close");
                return ImageWriteResult(ImageWriteError.sinkFailure);
            });
            assert(result.error == ImageWriteError.sinkFailure);
            assert(result.bytesWritten == (length == 1 ? 1 : 0));
            assert(readText(target) == "original");
            assert(!exists(staged));
        }
    }

    @safe unittest
    {
        auto result = mapSinkFailure(7, WriteError.destinationFailure);
        assert(!result.complete);
        assert(result.error == ImageWriteError.sinkFailure);
        assert(result.bytesWritten == 7);
    }
}
