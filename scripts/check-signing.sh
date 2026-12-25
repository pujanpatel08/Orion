#!/bin/bash
# Usage: scripts/check-signing.sh <Orion.app> [--save-dr]
# Checks that an Orion build is signed the stable way (see CLAUDE.md "Signing must stay stable").
# Prints PASS/FAIL per check; exits 0 only when all pass. Never prints the certificate name,
# the team ID or the designated requirement: they are compared in variables only.
set -uo pipefail
APP="${1:-}"
SAVE_DR="${2:-}"
[ -d "$APP" ] || { echo "usage: $0 <Orion.app> [--save-dr]" >&2; exit 2; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DR_FILE="$HOME/Library/Application Support/Orion/signing/designated.txt"
fails=0
result() { if [ "$1" = 0 ]; then echo "PASS $2"; else echo "FAIL $2"; fails=$((fails + 1)); fi; }

codesign --verify --strict --verbose=2 "$APP" >/dev/null 2>&1; result $? "signature verifies"

info="$(codesign -dvv "$APP" 2>&1)"
grep -qx "Identifier=dev.pujanpatel08.orion" <<<"$info"; result $? "identifier is dev.pujanpatel08.orion"
grep -E "^CodeDirectory .*flags=[^ ]*runtime" <<<"$info" >/dev/null; result $? "hardened runtime on"
grep -q "^Authority=Apple Development:" <<<"$info"; result $? "authority is Apple Development"

want_team="$(sed -n 's/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*\([A-Z0-9]*\).*/\1/p' "$ROOT/app/Config/Signing.local.xcconfig" 2>/dev/null | head -1)"
have_team="$(sed -n 's/^TeamIdentifier=//p' <<<"$info")"
[ -n "$want_team" ] && [ "$want_team" = "$have_team" ]; result $? "team matches Signing.local"

ents="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null)"
ent_ok="$(python3 -I -c '
import plistlib, sys
d = sys.stdin.buffer.read()
try:
    e = plistlib.loads(d) if d.strip() else {}
except Exception:
    e = None
want = {"com.apple.security.device.audio-input": True, "com.apple.security.automation.apple-events": True, "com.apple.security.personal-information.addressbook": True, "com.apple.security.personal-information.calendars": True, "com.apple.security.personal-information.location": True}
print("yes" if e == want else "no")' <<<"$ents")"
[ "$ent_ok" = "yes" ]; result $? "entitlements exact"

[ ! -e "$APP/Contents/embedded.provisionprofile" ]; result $? "no embedded provisioning profile"

dr="$(codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => //p')"
if [ ! -f "$DR_FILE" ] && [ "$SAVE_DR" = "--save-dr" ] && [ -n "$dr" ]; then
    mkdir -p "$(dirname "$DR_FILE")" && chmod 700 "$(dirname "$DR_FILE")"
    (umask 077 && printf '%s\n' "$dr" > "$DR_FILE")
    echo "SAVED DR"
fi
saved="$(cat "$DR_FILE" 2>/dev/null)"
[ -n "$dr" ] && [ "$dr" = "$saved" ]; result $? "DR unchanged"
[ -n "$saved" ] && codesign --verify --test-requirement="=$saved" "$APP" >/dev/null 2>&1; result $? "DR test-requirement passes"

[ "$fails" = 0 ]
