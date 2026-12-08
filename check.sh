#!/bin/sh
set -eu
# Select a single explicit compiler for controlled matrix cells; preserve the
# historical two-family default for an ordinary local smoke.
imageio_dub="${DUB:-dub}"
if [ "$#" -eq 0 ]; then set -- dmd ldc2; fi
for compiler do
    "$imageio_dub" test --compiler="$compiler" --force
done
echo "imageio-d checks passed"
