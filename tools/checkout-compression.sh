#!/usr/bin/env bash
# Stage the same compression-d revision used by DUB for path-based experiments.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
revision=$(sed -nE 's/^dependency "compression-d" repository="git\+https:\/\/github\.com\/alex-1974\/compression-d\.git" version="([0-9a-f]{40})"$/\1/p' "$root/dub.sdl")
[[ "$revision" =~ ^[0-9a-f]{40}$ ]]
git init -q "$1"
git -C "$1" fetch --depth 1 https://github.com/alex-1974/compression-d.git "$revision"
git -C "$1" checkout --detach FETCH_HEAD
