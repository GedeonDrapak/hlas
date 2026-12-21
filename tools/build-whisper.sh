#!/bin/bash
# Keep the caller's whisper.cpp checkout untouched. The optimization is
# deliberately tied to the reviewed upstream encoder and cache layout.
set -euo pipefail
src=$1
target=$2
pin=d1be6fde11ac6e0407606b4e42fe72d34add8037
mkdir -p .build Vendor/lib
tmp=$(mktemp -d "$PWD/.build/whisper.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
if [[ "$(git -C "$src" rev-parse HEAD 2>/dev/null || true)" == "$pin" ]] && git -C "$src" diff --quiet HEAD -- src include ggml CMakeLists.txt; then
    git -C "$src" archive "$pin" | tar -xf - -C "$tmp"
    patch -d "$tmp" -p1 <tools/whisper-reuse.patch
    src=$tmp
else
    echo "Using stock whisper.cpp. For single-pass language selection, use $pin." >&2
fi
cmake -S "$src" -B "$tmp/build-hlas" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET="$target" \
    -DBUILD_SHARED_LIBS=OFF -DWHISPER_BUILD_EXAMPLES=OFF \
    -DWHISPER_BUILD_TESTS=OFF -DGGML_METAL_EMBED_LIBRARY=ON
cmake --build "$tmp/build-hlas" -j 6
find "$tmp/build-hlas" -name "*.a" -exec cp {} Vendor/lib/ \;
cp "$src"/include/whisper.h "$src"/ggml/include/*.h Sources/CWhisper/include/
