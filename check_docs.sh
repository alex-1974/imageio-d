#!/bin/sh
set -eu

# DDOX renders the public Ddoc surface into docs/ and writes its intermediate
# JSON beside the package root. The generated site is a build artifact; the
# source Ddoc comments remain authoritative and are reviewed in Git.
dub build -b ddox

test -s docs/index.html
test -s docs/imageio.html
test -s docs/imageio/region.html
test -s docs/imageio/tiff.html
test -s docs/imageio/format/probeImageFormat.html
test -s docs/imageio/animation/inspectAnimation.html
test -s docs/imageio/animation/readAnimationFrame.html
test -s docs/imageio/animation/writeAnimation.html
test -s docs/imageio/icon/inspectIcon.html
test -s docs/imageio/icon/readIconRepresentation.html
test -s docs/imageio/icon/writeIcon.html
test -s docs/imageio/webp/inspectWebp.html
test -s docs/imageio/format/formatCapabilities.html
test -s docs/imageio/format/FormatCapabilities.html
test -s docs/imageio/metadata/inspectImageMetadata.html
test -s docs/imageio/metadata/transferMetadata.html
test -s docs/imageio/metadata/inspectPngRepresentation.html
test -s docs/imageio/region/SampleRepresentation.html
test -s docs/imageio/read/RasterStorageInfo.html
test -s docs/imageio/read/NetpbmImageInfo.html
test -s docs/imageio/format/QoiColorSpace.html
test -s docs/imageio/read/inspectImage.html
test -s docs/imageio/read/readImage.html
test -s docs/imageio/read/readImageRegion.html
test -s docs/imageio/tiff_write/ImageEncodeRequest.html
test -s docs/imageio/tiff_write/writeImage.html
echo "imageio-d DDOX documentation passed"
