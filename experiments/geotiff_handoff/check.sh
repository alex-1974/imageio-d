#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
build="$root/.build"
oracle_python=${GDAL_PYTHON:-/usr/bin/python3}
imageio_dub=${DUB:-dub}
mkdir -p "$build"

check_revision()
{
    curl --fail --silent --show-error --max-time 30 --max-filesize 16 \
        --range 0-15 --dump-header "$build/sentinel.headers" --output /dev/null "$location"
    tr -d '\r' < "$build/sentinel.headers" > "$build/sentinel.normalized"
    rg -qi '^HTTP/[^ ]+ 206 ' "$build/sentinel.normalized"
    rg -qi '^Content-Range: bytes 0-15/117459629$' "$build/sentinel.normalized"
    rg -qi '^ETag: "de3c66fdf64960b2a7b4d72ecb928ecb-15"$' "$build/sentinel.normalized"
}

case "${1:-}" in
    --sentinel)
        shift
        location=https://sentinel-cogs.s3.amazonaws.com/sentinel-s2-l2a-cogs/12/R/UU/2024/4/S2A_12RUU_20240421_0_L2A/B02.tif
        source_name=sentinel
        x=5400 y=5700 width=256 height=256
        check_revision
        ;;
    *)
        location="$build/local-cog.tif"
        source_name=local
        x=116 y=118 width=48 height=42
        "$oracle_python" "$root/oracle.py" fixture "$location"
        ;;
esac

# DUB 1.42 can omit this nested dependency of the path package in a cold cache.
"$imageio_dub" fetch compression-d@0.3.0
if [ "$#" -eq 0 ]; then set -- dmd ldc2; fi
for compiler do
    output="$build/$source_name-$compiler"
    mkdir -p "$output"
    "$imageio_dub" run --root="$root" --compiler="$compiler" --build=debug -- \
        "$location" "$output" "$x" "$y" "$width" "$height"
    "$oracle_python" "$root/oracle.py" verify "$location" "$output"
done

if [ "$source_name" = "sentinel" ]; then check_revision; fi
