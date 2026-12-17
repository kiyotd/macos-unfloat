#!/bin/bash
# Builds build/Unfloat.app.   Usage: ./build-app.sh [debug|release]
# Signs with the first Developer ID / Apple Development identity found, or ad hoc if there is none.
# Set SIGN_ID to choose another identity. With an ad hoc signature, macOS asks for the
# Accessibility permission again after every rebuild.
set -euo pipefail
cd "$(dirname "$0")"
CONFIG="${1:-release}"
APP="build/Unfloat.app"

swift build -c "$CONFIG"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$(swift build -c "$CONFIG" --show-bin-path)/Unfloat" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"

IDS="$(security find-identity -p codesigning -v 2>/dev/null || true)"
pick() { grep -m1 "$1" <<<"$IDS" | sed -E 's/.*\) ([0-9A-F]+) .*/\1/' || true; }
SIGN_ID="${SIGN_ID:-$(pick 'Developer ID Application')}"
SIGN_ID="${SIGN_ID:-$(pick 'Apple Development')}"
if [ -n "$SIGN_ID" ]; then
    codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$APP"
else
    codesign --force --sign - "$APP"
fi
echo "Built $APP ($CONFIG)"
