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

# Signing. macOS ties its privacy approvals (removable volumes: the disc in the drive; Documents, Desktop...) to the app's
# code signature. An ad-hoc signature is the hash of this very binary, so every rebuild is a new app that is asked again,
# and a dialog that was missed or refused leaves the disc invisible to the app. A certificate gives a signature that stays
# the same across builds, so the approval is given once.
#   CODESIGN_IDENTITY="Apple Development: Name (ID)"   use this identity (a name or a hash from `security find-identity`)
#   CODESIGN_IDENTITY=-                                ad-hoc, as before
# Without the variable the first Apple Development / Developer ID / Mac Developer identity in the keychain is used,
# and ad-hoc when there is none. No hardened runtime (--options runtime): it would stop the app from loading the Homebrew
# libraries (libdvdread, libdvdcss, libaacs), which are signed by someone else.
IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -En 's/^ *[0-9]+\) ([0-9A-F]{40}) "(Apple Development|Developer ID Application|Mac Developer)[^"]*".*/\1/p' \
        | head -n 1 || true)"
fi
if [ -z "$IDENTITY" ]; then
    IDENTITY="-"
    echo "Note: no signing certificate found, so the app is signed ad hoc. macOS will ask for access to the disc again after every build."
fi
codesign --force --deep --sign "$IDENTITY" "$APP"
cp "$BIN/dvdtool" build/dvdtool

if [ "$IDENTITY" = "-" ]; then
    echo "Signed: ad hoc"
else
    echo "Signed: $(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -n 1)"
fi
echo "Built: $APP"
echo "       build/dvdtool"
