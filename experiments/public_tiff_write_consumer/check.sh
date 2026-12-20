#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT HUP INT TERM

python3 - "$build" <<'PY'
import pathlib, sys
build = pathlib.Path(sys.argv[1])
for width, name in ((19, "input.raw"), (13, "single-lossless.raw")):
    data = bytearray()
    for y in range(11):
        for x in range(width):
            for c in range(3):
                data.extend((x * 139 + y * 773 + c * 3271).to_bytes(2, "little"))
    (build / name).write_bytes(data)
(build / "single-tile.raw").write_bytes(bytes([76]) * (16 * 16))
PY

for compiler in dmd ldc2; do
    dub build --root="$root" --compiler="$compiler" --build=release-nobounds
    "$root/imageio-public-tiff-write-consumer" 19 11 3 2 \
        "$build/input.raw" "$build/output-$compiler.tif" metadata
    gdal_translate -q -of ENVI -ot UInt16 -co INTERLEAVE=BIP \
        "$build/output-$compiler.tif" "$build/decoded-$compiler"
    cmp "$build/input.raw" "$build/decoded-$compiler"
    report=$(gdalinfo "$build/output-$compiler.tif")
    echo "$report" | grep -F "Size is 19, 11" >/dev/null
    test "$(echo "$report" | grep -c '^Band ')" -eq 3
    echo "$report" | grep -F "Type=UInt16" >/dev/null
    echo "$report" | grep -F "NoData Value=-9999" >/dev/null
    "$root/imageio-public-tiff-write-consumer" 19 11 3 2 \
        "$build/input.raw" "$build/big-$compiler.tif" big
    bigReport=$(gdalinfo "$build/big-$compiler.tif")
    echo "$bigReport" | grep -F "Size is 19, 11" >/dev/null
    echo "$bigReport" | grep -F "Type=UInt16" >/dev/null
    for mode in tile tile-deflate tile-packbits tile-lzw; do
        for width in 13 19; do
            input="$build/input.raw"
            if [ "$width" -eq 13 ]; then input="$build/single-lossless.raw"; fi
            output="$build/$mode-$width-$compiler"
            "$root/imageio-public-tiff-write-consumer" "$width" 11 3 2 \
                "$input" "$output.tif" "$mode"
            tileReport=$(gdalinfo "$output.tif")
            echo "$tileReport" | grep -F "Size is $width, 11" >/dev/null
            echo "$tileReport" | grep -F "Type=UInt16" >/dev/null
            gdal_translate -q -of ENVI -ot UInt16 -co INTERLEAVE=BIP \
                "$output.tif" "$output.raw"
            cmp "$input" "$output.raw"
        done
    done
    "$root/imageio-public-tiff-write-consumer" 19 11 3 1 \
        "$build/input.raw" "$build/tile-jpeg-$compiler.tif" tile-jpeg
    jpegReport=$(gdalinfo "$build/tile-jpeg-$compiler.tif")
    echo "$jpegReport" | grep -F "Size is 19, 11" >/dev/null
    echo "$jpegReport" | grep -F "Type=Byte" >/dev/null
    echo "$jpegReport" | grep -F "COMPRESSION=JPEG" >/dev/null
    "$root/imageio-public-tiff-write-consumer" 16 16 1 1 \
        "$build/single-tile.raw" "$build/single-jpeg-$compiler.tif" tile-jpeg
    gdal_translate -q -of ENVI -ot Byte \
        "$build/single-jpeg-$compiler.tif" "$build/single-decoded-$compiler"
    python3 - "$build/single-decoded-$compiler" <<'PY'
import pathlib, sys
data = pathlib.Path(sys.argv[1]).read_bytes()
assert len(data) == 16 * 16
assert all(abs(sample - 76) <= 2 for sample in data)
PY
    "$root/imageio-public-tiff-write-consumer" 19 11 3 2 \
        "$build/input.raw" "$build/big-metadata-$compiler.tif" big-metadata
    bigMetadataReport=$(gdalinfo "$build/big-metadata-$compiler.tif")
    echo "$bigMetadataReport" | grep -F "NoData Value=-9999" >/dev/null
done
echo 'public TIFF write consumer passed under DMD/LDC'
