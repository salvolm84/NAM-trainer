#!/bin/zsh
# Builds TONE3000's nam-a2-vulkan-trainer (GPL-3.0, by Mike Oliphant) with its Vulkan
# GPU backend, and stages it in vendor/nam-a2-vulkan-trainer for build_app.sh to bundle.
#
# Build-time requirements (Homebrew): cmake molten-vk vulkan-headers vulkan-loader shaderc
# Run-time: nothing. The trainer loads the libMoltenVK.dylib staged next to it.
set -euo pipefail

ROOT="${0:A:h:h}"
REPO="https://github.com/tone-3000/nam-a2-vulkan-trainer.git"
COMMIT="bfdfd111ae7351c09fdcaad5c9c172fd839803c6"   # v0.5.0, tested 2026-12-29
# apple-m1 runs on every Apple Silicon Mac; use TARGET_ARCH=native for this Mac only.
TARGET_ARCH="${TARGET_ARCH:-apple-m1}"
WORK="$ROOT/.build/vulkan-trainer"
OUT="$ROOT/vendor/nam-a2-vulkan-trainer"

for dep in cmake molten-vk vulkan-headers vulkan-loader shaderc; do
  if ! brew list --versions "$dep" >/dev/null 2>&1; then
    echo "Missing build dependency: $dep"
    echo "Install with: brew install cmake molten-vk vulkan-headers vulkan-loader shaderc"
    exit 1
  fi
done
BREW_PREFIX="$(brew --prefix)"

mkdir -p "$WORK"
if [[ ! -d "$WORK/src/.git" ]]; then
  git clone "$REPO" "$WORK/src"
fi
git -C "$WORK/src" fetch --quiet origin
git -C "$WORK/src" checkout --quiet "$COMMIT"
git -C "$WORK/src" submodule update --init --recursive --depth 1

cmake -S "$WORK/src" -B "$WORK/build" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCPUGRAD_GPU=ON \
  -DTARGET_ARCH="$TARGET_ARCH" \
  -DCMAKE_PREFIX_PATH="$BREW_PREFIX"
cmake --build "$WORK/build" --target nam-cpu-trainer nam-eval -j "$(sysctl -n hw.ncpu)"

rm -rf "$OUT"
mkdir -p "$OUT"
cp "$WORK/build/nam-cpu-trainer" "$OUT/"
cp "$WORK/build/nam-eval/nam-eval" "$OUT/"
cp "$BREW_PREFIX/lib/libMoltenVK.dylib" "$OUT/"
chmod u+w "$OUT/libMoltenVK.dylib"
cp "$WORK/src/LICENSE" "$OUT/LICENSE-nam-a2-vulkan-trainer.txt"
cp "$WORK/src/THIRD-PARTY-NOTICES.txt" "$OUT/"
cat > "$OUT/SOURCE.txt" <<EOF
nam-a2-vulkan-trainer (GPL-3.0-only), built from:
  $REPO
  commit $COMMIT, TARGET_ARCH=$TARGET_ARCH
libMoltenVK.dylib (Apache-2.0) from Homebrew molten-vk $(brew list --versions molten-vk | awk '{print $2}')
EOF

"$OUT/nam-cpu-trainer" --version
echo "Staged in $OUT"
