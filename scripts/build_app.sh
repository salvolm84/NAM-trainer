#!/bin/zsh
# Builds "NAM Batch Trainer.app" into ./build (Apple Silicon, ad-hoc signed).
set -euo pipefail

ROOT="${0:A:h:h}"
APP_NAME="NAM Batch Trainer"
APP="$ROOT/build/$APP_NAME.app"
VERSION="1.0.0"

cd "$ROOT"
swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/NAMBatchTrainer"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/NAMBatchTrainer"
cp "$ROOT/Sources/NAMBatchTrainer/Resources/nam_worker.py" "$APP/Contents/Resources/"
mkdir -p "$APP/Contents/Resources/Licenses"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/Licenses/LICENSE-NAM-Batch-Trainer.txt"
if [[ -f "$ROOT/Sources/NAMBatchTrainer/Resources/AppIcon.icns" ]]; then
  cp "$ROOT/Sources/NAMBatchTrainer/Resources/AppIcon.icns" "$APP/Contents/Resources/"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>local.nambatchtrainer.app</string>
  <key>CFBundleExecutable</key><string>NAMBatchTrainer</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>WAVE Audio Capture</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>com.microsoft.waveform-audio</string></array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Folder of Captures</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.folder</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

# Optional second engine: TONE3000's nam-a2-vulkan-trainer (scripts/build_vulkan_trainer.sh).
VK="$ROOT/vendor/nam-a2-vulkan-trainer"
if [[ -x "$VK/nam-cpu-trainer" ]]; then
  mkdir -p "$APP/Contents/Helpers" "$APP/Contents/Resources/Licenses"
  cp "$VK/nam-cpu-trainer" "$VK/nam-eval" "$VK/libMoltenVK.dylib" "$APP/Contents/Helpers/"
  cp "$VK/LICENSE-nam-a2-vulkan-trainer.txt" "$VK/THIRD-PARTY-NOTICES.txt" "$VK/SOURCE.txt" \
     "$APP/Contents/Resources/Licenses/"
  # Nested code is signed before the app that contains it.
  for f in "$APP/Contents/Helpers/"*; do
    codesign --force --sign - --timestamp=none "$f"
  done
  echo "Bundled Vulkan engine: $("$VK/nam-cpu-trainer" --version | tail -1)"
else
  echo "Vulkan engine not bundled (run scripts/build_vulkan_trainer.sh to include it)."
fi

codesign --force --sign - --timestamp=none "$APP"
echo "Built: $APP"
