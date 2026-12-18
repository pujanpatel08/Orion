#!/bin/bash
# Full M0 voice benchmark: every stage in its own process, results merged into one JSON.
# Run it alone (no other benchmark or heavy app running), on AC power, with Ollama's
# models unloaded. Usage:
#   ./run_all.sh                      # full run -> ../results/voice.json, WAVs -> audio/tts/
#   ./run_all.sh --reps 3             # extra args go to every stage (see voicebench usage)
# Env: OUT=<json> TTS_DIR=<dir> COLD=0 (reuse the CoreML compile cache instead of a cold one)
#
# COLD=1 (default) runs a copy of the binary under a fresh name. CoreML keeps its compiled
# ANE programs per executable name (~/Library/Caches/<name>/com.apple.e5rt.e5bundlecache),
# so every stage's first_load then includes the real first-launch compile, while
# second_load shows the cached (every-later-launch) load. The fresh cache directory this
# script creates is removed at the end. Models must already be downloaded (a smoke run or
# an earlier run does that); loads that still download are flagged in the JSON.
set -euo pipefail
cd "$(dirname "$0")"
OUT="${OUT:-../results/voice.json}"
TTS_DIR="${TTS_DIR:-audio/tts}"
COLD="${COLD:-1}"

[ -d vendor/FluidAudio/.git ] || ./fetch_fluidaudio.sh
[ -f audio/manifest.json ] || ./make_audio.sh
swift build -c release 2>&1 | tail -1
BIN=.build/release/voicebench
NAME=""
if [ "$COLD" = 1 ]; then
  NAME="voicebench-cold-$(date +%Y%m%d%H%M%S)"
  mkdir -p .build/cold
  cp "$BIN" ".build/cold/$NAME"
  BIN=".build/cold/$NAME"
fi
cleanup() {
  if [ -n "$NAME" ]; then
    rm -f ".build/cold/$NAME"
    case "$NAME" in voicebench-cold-*) rm -rf "$HOME/Library/Caches/$NAME" ;; esac
  fi
}
trap cleanup EXIT

if [ -f "$OUT" ]; then mv "$OUT" "${OUT%.json}.prev-$(date +%Y%m%d%H%M%S).json"; fi
PWR="$(pmset -g batt)"; case "$PWR" in *"AC Power"*) ;; *) echo "WARNING: not on AC power" ;; esac
"$BIN" machine-state --label before --out "$OUT"
for stage in vad asr-stream asr-final tts-phonon tts-kokoro; do
  echo "== $stage"
  "$BIN" "$stage" --out "$OUT" --tts-dir "$TTS_DIR" "$@"
  "$BIN" machine-state --label "after_$stage" --out "$OUT"
done
echo "done: $OUT"
