#!/bin/bash
# Usage: [BUILD_NUMBER=n] scripts/install.sh
# Builds Orion (Release), syncs the brain into ~/Library/Application Support/Orion,
# installs to /Applications/Orion.app, checks the signing and launches it.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
LSR=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
BUILT="build/dd.noindex/Build/Products/Release/Orion.app"
DEST="/Applications/Orion.app"

[ -f app/Config/Signing.local.xcconfig ] || { echo "missing app/Config/Signing.local.xcconfig" >&2; exit 1; }
security find-identity -v -p codesigning | grep -q "Apple Development" \
    || { echo "no Apple Development signing identity" >&2; exit 1; }

xcodebuild -project app/Orion.xcodeproj -scheme Orion -configuration Release -destination 'platform=macOS' \
    -derivedDataPath build/dd.noindex -allowProvisioningUpdates -onlyUsePackageVersionsFromResolvedFile \
    ${BUILD_NUMBER:+CURRENT_PROJECT_VERSION=$BUILD_NUMBER} build 2>&1 | grep -E "error:|\*\* BUILD" || true
[ -x "$BUILT/Contents/MacOS/Orion" ] || { echo "build failed" >&2; exit 1; }

scripts/sync-brain.sh release
VENV="$HOME/Library/Application Support/Orion/brain/.venv"
ls "$VENV"/lib/python3.*/site-packages/orion_brain/persona/rules_v1.md >/dev/null 2>&1 \
    || { echo "persona rules missing from the release brain" >&2; exit 1; }

# A build with an embedded profile stops launching when the profile expires: never install one.
if [ -e "$BUILT/Contents/embedded.provisionprofile" ]; then
    echo "FAIL no embedded provisioning profile"; exit 1
fi

pid="$(pgrep -fx "$DEST/Contents/MacOS/Orion" || true)"
if [ -n "$pid" ]; then
    kill -TERM $pid
    for _ in $(seq 1 30); do kill -0 $pid 2>/dev/null || break; sleep 0.5; done
fi
rm -rf "$DEST"
ditto "$BUILT" "$DEST"
"$LSR" -f "$DEST"
"$LSR" -u "$ROOT/$BUILT" 2>/dev/null || true
"$LSR" -u "$ROOT/build/dd.noindex/Build/Products/Debug/Orion.app" 2>/dev/null || true

scripts/check-signing.sh "$DEST" --save-dr
open "$DEST"
