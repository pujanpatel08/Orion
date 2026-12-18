#!/bin/bash
# Checks out FluidAudio at the pinned release tag into vendor/ (gitignored) and removes
# its one prebuilt binary target (NeMo text normalization, an xcframework hosted as a
# release asset of a different repo, FluidInference/text-processing-rs). SwiftPM fetches
# every binary target in a manifest even when its trait is off, and that asset is not
# on this spike's download allowlist. The target is optional upstream (trait
# "NemoTextProcessing", code guarded by canImport); all other sources are untouched.
set -euo pipefail
cd "$(dirname "$0")"
TAG=v0.18.7
COMMIT=a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb
mkdir -p vendor
if [ ! -d vendor/FluidAudio/.git ]; then
  git clone --quiet --depth 1 --branch "$TAG" https://github.com/FluidInference/FluidAudio vendor/FluidAudio
fi
got=$(git -C vendor/FluidAudio rev-parse HEAD)
[ "$got" = "$COMMIT" ] || { echo "FluidAudio HEAD $got != $COMMIT ($TAG)"; exit 1; }
/usr/bin/python3 - vendor/FluidAudio/Package@swift-6.2.swift <<'PY'
import sys, re
p = sys.argv[1]
s = open(p).read()
if "NemoTextProcessing.xcframework.zip" not in s:
    print("manifest already patched"); sys.exit(0)
dep = re.compile(r'\n\s*// The prebuilt xcframework has no visionOS or tvOS slice\.\n\s*\.target\(\n\s*name: "NemoTextProcessing",\n[^\n]*traits: \["NemoTextProcessing"\]\)\n\s*\),')
binary = re.compile(r'\n\s*\.binaryTarget\(\n\s*name: "NemoTextProcessing",.*?checksum: "[0-9a-f]+"\n\s*\),', re.S)
s, n1 = dep.subn("", s)
s, n2 = binary.subn("", s)
assert n1 == 1 and n2 == 1, (n1, n2)
open(p, "w").write(s)
print("patched: removed NemoTextProcessing binary target and its dependency entry")
PY
git -C vendor/FluidAudio diff --stat
