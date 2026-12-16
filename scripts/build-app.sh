#!/bin/zsh
# Builds Vocally.app (and optionally a DMG) into ./dist.
#   scripts/build-app.sh          build dist/Vocally.app
#   scripts/build-app.sh --dmg    also create dist/Vocally.dmg
set -euo pipefail

ROOT="${0:A:h:h}"
DIST="$ROOT/dist"
APP="$DIST/Vocally.app"
ICON_DIR="$ROOT/.build/icon"

cd "$ROOT"

# The macOS 27 SDK's SwiftUI makes @State a macro, and the Command Line Tools don't ship the plugin that expands it
# (only Xcode does). Without Xcode, build against the newest macOS 26 SDK that's installed instead.
CLT="/Library/Developer/CommandLineTools"
if [[ -z "${SDKROOT:-}" && "$(xcode-select -p)" == "$CLT" && ! -e "$CLT/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]]; then
  SDK=( "$CLT"/SDKs/MacOSX26.<->*.sdk(N) )
  if (( ${#SDK} )); then
    export SDKROOT="${SDK[-1]}"
    echo "▸ Using ${SDKROOT:t} (this macOS SDK needs Xcode for SwiftUI)"
  fi
fi

echo "▸ Compiling (release)…"
swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/Vocally"

echo "▸ Generating app icon…"
if [[ ! -f "$ICON_DIR/AppIcon.icns" ]]; then
  mkdir -p "$ICON_DIR/AppIcon.iconset"
  swift scripts/make-icon.swift "$ICON_DIR/AppIcon-1024.png"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$ICON_DIR/AppIcon-1024.png" --out "$ICON_DIR/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$ICON_DIR/AppIcon-1024.png" --out "$ICON_DIR/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICON_DIR/AppIcon.iconset" -o "$ICON_DIR/AppIcon.icns"
fi

echo "▸ Assembling bundle…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Vocally"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$ICON_DIR/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

echo "▸ Signing…"
# Use a stable identity if one exists so macOS keeps Accessibility/Microphone grants across rebuilds.
IDENTITY="${VOCALLY_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
if [[ -n "$IDENTITY" ]]; then
  codesign --force --options runtime --entitlements Resources/Vocally.entitlements --sign "$IDENTITY" "$APP"
  echo "  signed with: $IDENTITY"
else
  codesign --force --entitlements Resources/Vocally.entitlements --sign - "$APP"
  echo "  ad-hoc signed (no developer certificate found)"
fi

if [[ "${1:-}" == "--dmg" ]]; then
  echo "▸ Creating DMG…"
  STAGE="$DIST/dmg"
  rm -rf "$STAGE" "$DIST/Vocally.dmg"
  mkdir -p "$STAGE"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "Vocally" -srcfolder "$STAGE" -ov -format UDZO "$DIST/Vocally.dmg" >/dev/null
  rm -rf "$STAGE"
  echo "  $DIST/Vocally.dmg"
fi

echo "✓ Built $APP"
