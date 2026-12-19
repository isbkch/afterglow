#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

APP="build/Afterglow.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/Afterglow" "$APP/Contents/MacOS/Afterglow"
cp Resources/Info.plist "$APP/Contents/Info.plist"

if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

if ! xcrun metal --version >/dev/null 2>&1; then
  echo "The Metal compiler is missing. Install it with: xcodebuild -downloadComponent MetalToolchain" >&2
  exit 1
fi
xcrun metal -std=metal4.0 -O3 Shaders/Scene.metal -o "$APP/Contents/Resources/Scene.metallib"

# Full Disk Access is tied to the signature, so a real certificate keeps it across builds.
IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ { print $2; exit }' || true)}"
codesign --force --sign "${IDENTITY:--}" --options runtime "$APP"
codesign --verify --strict "$APP"

echo "$PWD/$APP"
