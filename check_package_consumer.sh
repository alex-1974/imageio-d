#!/bin/sh
set -eu

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
archive="$tmp/imageio-d.tar.gz"
git archive --format=tar.gz --prefix=imageio-d/ HEAD > "$archive"
tar -xzf "$archive" -C "$tmp"

test -s "$tmp/imageio-d/LICENSE"
test -s "$tmp/imageio-d/dub.sdl"
test -d "$tmp/imageio-d/source/imageio"

mkdir -p "$tmp/consumer/source"
cat > "$tmp/consumer/dub.sdl" <<EOF
name "imageio-d-clean-consumer"
targetType "executable"
dependency "imageio-d" path="../imageio-d"
sourcePaths "source"
dflags "-preview=dip1000"
EOF
cp "$tmp/imageio-d/tests/consumer/unified_io.d" "$tmp/consumer/source/"
cat > "$tmp/consumer/source/app.d" <<'EOF'
import imageio;
import unified_io : verifyUnifiedIO;
import transport : MemorySink, MemorySource;

void main()
{
    auto sink = new MemorySink();
    ubyte[3] pixel = [255, 0, 0];
    auto result = writePng(sink, PngWriteInfo(1, 1, 8, 2), pixel[], 3);
    assert(result.complete);
    auto jpegSink = new MemorySink();
    auto jpeg = writeJpeg(jpegSink, JpegWriteInfo(1, 1, 3), pixel[], 3);
    assert(jpeg.complete);
    auto tiffSink = new MemorySink();
    auto tiff = writeClassicTiff(tiffSink, TiffWriteInfo(1, 1, 3, 1),
        pixel[], 3);
    assert(tiff.complete);

    auto bigTiffSink = new MemorySink();
    auto bigTiff = writeBigTiff(bigTiffSink, TiffWriteInfo(1, 1, 3, 1), pixel[], 3);
    assert(bigTiff.complete);

    MetadataEntry[8] entries;
    auto inventory = inspectImageMetadata(ImageFormat.png, sink.data, entries[]);
    assert(inventory.complete);
    assert(inventory.fieldState(entries[], MetadataKind.text) == MetadataState.absent);
    auto representation = inspectPngRepresentation(sink.data);
    assert(representation.error == ImageReadError.none);
    assert(representation.representation.samples.bitDepth == 8);

    assert(probeImageFormat(new MemorySource(sink.data)).format == ImageFormat.png);
    assert(probeImageFormat(new MemorySource(jpegSink.data)).format == ImageFormat.jpeg);
    assert(probeImageFormat(new MemorySource(tiffSink.data)).format == ImageFormat.tiff);
    assert(probeImageFormat(new MemorySource(bigTiffSink.data)).format == ImageFormat.bigTiff);
    assert(formatCapabilities(ImageFormat.tiff, ImageIODirection.read)
        .supports(FormatVariant.tiffTiles));
    assert(!formatCapabilities(ImageFormat.tiff, ImageIODirection.write)
        .supports(FormatVariant.tiffTiles));
    verifyUnifiedIO();
}
EOF
imageio_dub="${DUB:-dub}"
if [ "$#" -eq 0 ]; then set -- dmd ldc2; fi
for compiler do
    "$imageio_dub" run --root="$tmp/consumer" --compiler="$compiler" \
        --build=debug --skip-registry=all --force
done
echo 'clean package archive consumer passed'
