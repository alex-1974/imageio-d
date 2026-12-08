#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
imageio_dub="${DUB:-dub}"
version="$("$imageio_dub" --version)"
[[ "$version" == *1.40.0* ]] || { echo "Controlled comparison requires DUB 1.40.0: $version" >&2; exit 1; }
if [[ $# == 0 ]]; then set -- dmd-2.111.0 dmd-2.112.1 dmd-2.113.0 ldc-1.41.0 ldc-1.42.0 ldc-1.43.0; fi
for compiler do
    "$compiler" --version
    DUB="$imageio_dub" bash check.sh "$compiler"
    "$imageio_dub" build --compiler="$compiler" --build=release --force
    "$imageio_dub" build --root=experiments/multichannel_tiff_regression --compiler="$compiler" --build=release --force
    python3 experiments/multichannel_tiff_regression/check.py experiments/multichannel_tiff_regression/multichannel-tiff-regression
    "$imageio_dub" build --root=experiments/native_tiff_regression --compiler="$compiler" --build=release --force
    python3 experiments/native_tiff_regression/check.py experiments/native_tiff_regression/native-tiff-regression
    echo "IMAGEIO_CONTROLLED_MATRIX_PASS=$compiler; dub=1.40.0"
done
