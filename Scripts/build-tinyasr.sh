#!/bin/bash
# Build the vendored tinyasr static library and header into Features/Dictation/Helper/TinyASR.
# The output is committed, like RaycastRuntime.generated.js, so building Tinycast never needs Rust.
#
# Usage: Scripts/build-tinyasr.sh   (needs rustup with aarch64- and x86_64-apple-darwin targets)
# Bump REVISION together with DictationModel.tinyASRRevision when the model files change.
set -euo pipefail
cd "$(dirname "$0")/.." || exit 1

REPOSITORY=https://github.com/dkaraush/tinyasr
REVISION=074a32767c4e9a1088355399156372b38ee09354
OUT=Tinycast/Features/Dictation/Helper/TinyASR
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

git -C "$WORK" init -q
git -C "$WORK" fetch -q --depth 1 "$REPOSITORY" "$REVISION"
git -C "$WORK" checkout -q FETCH_HEAD

slices=()
for target in aarch64-apple-darwin x86_64-apple-darwin; do
    MACOSX_DEPLOYMENT_TARGET=26.0 cargo build --quiet --release --features c-api \
        --manifest-path "$WORK/Cargo.toml" --target "$target" --target-dir "$WORK/target"
    cp "$WORK/target/$target/release/libtinyasr.a" "$WORK/$target.a"
    # Debug info and local symbols are 90% of the archive and never reach the stripped helper.
    strip -S -x "$WORK/$target.a"
    slices+=("$WORK/$target.a")
done

mkdir -p "$OUT"
lipo -create "${slices[@]}" -output "$OUT/libtinyasr.a"
cp "$WORK/include/tinyasr.h" "$OUT/tinyasr.h"
cp "$WORK/LICENSE" "$OUT/LICENSE"
echo "$REVISION" >"$OUT/REVISION"
echo "Built $OUT/libtinyasr.a from $REVISION"
