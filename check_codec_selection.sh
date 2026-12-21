#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
imageio_dub=${DUB:-dub}
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

git -C "$root" archive --format=tar --prefix=imageio-d/ HEAD > "$stage/package.tar"
tar -xf "$stage/package.tar" -C "$stage"
mkdir -p "$stage/consumer/source"
cp "$stage/imageio-d/tests/consumer/codec_selection.d" "$stage/consumer/source/app.d"
binary="$stage/consumer/imageio-codec-selection-consumer"
fixture="$stage/jpeg-in-tiff.tif"

# Compare defined implementation symbols, excluding compatible type metadata.
check_symbol()
{
    pattern=$1
    expected=$2
    if grep -Eq "$pattern" "$stage/symbols"; then
        present=yes
    else
        present=no
    fi
    if [ "$present" != "$expected" ]; then
        printf '%s: expected %s for %s, got %s\n' "$profile" "$expected" "$pattern" "$present" >&2
        exit 1
    fi
}

if [ "$#" -eq 0 ]; then set -- dmd ldc2; fi
"$imageio_dub" --version
for compiler do
    "$compiler" --version | sed -n '1,2p'
    for profile in library tiff-only png-only jpeg-only tiff-png tiff-jpeg png-jpeg bmp-only tga-only bmp-tga netpbm-only qoi-only netpbm-qoi gif-only png-icons ico-dib-only; do
        tiff=no png=no jpeg=no bmp=no tga=no netpbm=no qoi=no gif=no icons=no
        case "$profile" in library|tiff-only|tiff-png|tiff-jpeg) tiff=yes ;; esac
        case "$profile" in library|png-only|tiff-png|png-jpeg|png-icons) png=yes ;; esac
        case "$profile" in library|jpeg-only|tiff-jpeg|png-jpeg) jpeg=yes ;; esac
        case "$profile" in library|bmp-only|bmp-tga) bmp=yes ;; esac
        case "$profile" in library|tga-only|bmp-tga) tga=yes ;; esac
        case "$profile" in library|netpbm-only|netpbm-qoi) netpbm=yes ;; esac
        case "$profile" in library|qoi-only|netpbm-qoi) qoi=yes ;; esac
        case "$profile" in library|gif-only) gif=yes ;; esac
        case "$profile" in library|png-icons|ico-dib-only) icons=yes ;; esac
        cat > "$stage/consumer/dub.sdl" <<SDL
name "imageio-codec-selection-consumer"
targetType "executable"
dependency "imageio-d" path="../imageio-d"
subConfiguration "imageio-d" "$profile"
sourcePaths "source"
buildType "codec-check" {
    buildOptions "optimize" "inline"
}
SDL

        # Populate the locked dependency graph outside the timed build. Use
        # --force for a consistent compile/link measurement across profiles.
        "$imageio_dub" describe --root="$stage/consumer" --compiler="$compiler" >/dev/null
        start=$(date +%s%N)
        "$imageio_dub" build --root="$stage/consumer" --compiler="$compiler" \
            --build=codec-check --skip-registry=all --force
        finish=$(date +%s%N)
        "$binary" "$tiff" "$png" "$jpeg" "$bmp" "$tga" "$netpbm" "$qoi" "$gif" "$icons" "$fixture"

        nm --defined-only "$binary" > "$stage/symbols"
        check_symbol ' _D7imageio4tiff[0-9]+decodeInfo' "$tiff"
        check_symbol ' _D7imageio10tiff_write[0-9]+writeClassicTiffF' "$tiff"
        check_symbol ' _D7imageio8png_read[0-9]+readPngF' "$png"
        check_symbol ' _D7imageio9png_write[0-9]+writePngF' "$png"
        check_symbol ' _D7imageio7jpeg_io[0-9]+writeBaselineJpegF' "$jpeg"
        check_symbol ' _D11compression4jpeg[0-9]+decodeJpegF' "$jpeg"
        check_symbol ' _D11compression4jpeg[0-9]+encodeJpegF' "$jpeg"
        lzw=no
        if [ "$tiff" = yes ] || [ "$gif" = yes ]; then lzw=yes; fi
        check_symbol ' _D11compression3lzw[0-9]+decodeLzwF' "$lzw"
        check_symbol ' _D7imageio7formats3gif9animation[0-9]+readGifFrameF' "$gif"
        check_symbol ' _D7imageio7formats3gif6writer[0-9]+writeGifF' "$gif"
        check_symbol ' _D11compression8packbits[0-9]+decodePackBitsF' "$tiff"
        check_symbol ' _D7imageio7formats3bmp5codec[0-9]+readBmpF' "$bmp"
        check_symbol ' _D7imageio7formats3bmp5codec[0-9]+writeBmpF' "$bmp"
        check_symbol ' _D7imageio7formats3tga5codec[0-9]+readTgaF' "$tga"
        check_symbol ' _D7imageio7formats3tga5codec[0-9]+writeTgaF' "$tga"
        check_symbol ' _D7imageio7formats6netpbm5codec[0-9]+readNetpbmF' "$netpbm"
        check_symbol ' _D7imageio7formats6netpbm5codec[0-9]+writeNetpbmF' "$netpbm"
        check_symbol ' _D7imageio7formats3qoi5codec[0-9]+readQoiF' "$qoi"
        check_symbol ' _D7imageio7formats3qoi5codec[0-9]+writeQoiF' "$qoi"
        # The DIB-only build can inline the facade dispatch. Check the
        # shared native decoder, which both icon profiles actually use.
        check_symbol ' _D7imageio7formats4icon3dib[0-9]+decodeIconDibF' "$icons"
        check_symbol ' _D7imageio7formats4icon9container[0-9]+encodeIconF' "$icons"
        deflate=no
        if [ "$tiff" = yes ] || [ "$png" = yes ]; then deflate=yes; fi
        check_symbol ' _D11compression4zlib[0-9]+decodeZlibF' "$deflate"

        printf 'codec-selection compiler=%s profile=%s bytes=%s build_ms=%s\n' \
            "$compiler" "$profile" "$(wc -c < "$binary")" "$(( (finish - start) / 1000000 ))"
    done
done
