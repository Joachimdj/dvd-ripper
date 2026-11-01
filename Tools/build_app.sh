#!/bin/bash
# Builds "DVD Ripper.app" (and the dvdtool command-line program) into ./build
#   Tools/build_app.sh            release build
#   Tools/build_app.sh debug      debug build
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
swift build -c "$CONFIG" --product DVDRipper
swift build -c "$CONFIG" --product dvdtool
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

APP="build/DVD Ripper.app"
rm -rf "$APP" build/AppIcon.iconset
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/DVDRipper" "$APP/Contents/MacOS/DVDRipper"
cp Tools/Info.plist "$APP/Contents/Info.plist"

swift Tools/make_icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf build/AppIcon.iconset

# Ad-hoc signature: enough to run on the Mac that built it.
codesign --force --deep --sign - "$APP"
cp "$BIN/dvdtool" build/dvdtool

echo "Built: $APP"
echo "       build/dvdtool"
