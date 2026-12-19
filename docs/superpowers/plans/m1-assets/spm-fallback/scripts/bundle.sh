#!/bin/bash
# usage: scripts/bundle.sh <out-dir> [signing identity, default "-" = ad-hoc]
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$1"; IDENTITY="${2:--}"
swift build -c release --product Orion
BIN="$(swift build -c release --show-bin-path)/Orion"
APP="$OUT/Orion.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp "$BIN" "$APP/Contents/MacOS/Orion"
# any SwiftPM resource bundles (KeyboardShortcuts ships one) go in Resources/
for b in "$(dirname "$BIN")"/*.bundle; do [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"; done
REQ=()
[ "$IDENTITY" = "-" ] && REQ=(--requirements '=designated => identifier "dev.pujanpatel08.orion.proto.spm"')
codesign --force --sign "$IDENTITY" --options runtime --timestamp=none \
  --entitlements Support/Orion.entitlements "${REQ[@]}" "$APP"
codesign --verify --strict --verbose=2 "$APP"
