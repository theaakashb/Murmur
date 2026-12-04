#!/bin/bash
# Builds llama.cpp's iOS device and simulator slices into ios/Packages/LlamaBinary/llama.xcframework.
# The official release zip has no simulator slice, which CI and the unit tests need.
set -euo pipefail
TAG=b12977
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/Packages/LlamaBinary/llama.xcframework"
[ -d "$out" ] && exit 0
work="$(mktemp -d)"
git clone --quiet --depth 1 --branch "$TAG" https://github.com/ggml-org/llama.cpp "$work/llama.cpp"
(cd "$work/llama.cpp" && ./build-xcframework.sh ios-sim ios-device)
mv "$work/llama.cpp/build-apple/llama.xcframework" "$out"
rm -rf "$work"
