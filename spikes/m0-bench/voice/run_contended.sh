#!/bin/bash
# Voice benchmark under realistic LLM contention -> ../results/voice-with-llm.json
# Same stages and binary handling as run_all.sh, but first loads qwen3.5:9b-nvfp4 in Ollama
# (num_ctx 32768) and keeps it generating (one chat prompt, back to back) while the BUSY_STAGES run.
# Other stages run with Qwen loaded but idle. Qwen's decode tok/s is measured alone before and after.
# Records memory_pressure and `ollama ps` every 10 s while Qwen is busy. Unloads Qwen at the end.
#   ./run_contended.sh                # extra args go to every voicebench stage, as in run_all.sh
# Env: OUT=<json> TTS_DIR=<dir> COLD=0 BUSY_STAGES="asr-stream tts-phonon" BASELINE_N=8
set -euo pipefail
cd "$(dirname "$0")"
OUT="${OUT:-../results/voice-with-llm.json}"
TTS_DIR="${TTS_DIR:-audio/tts-with-llm}"
COLD="${COLD:-1}"
BUSY_STAGES="${BUSY_STAGES:-asr-stream tts-phonon}"
BASELINE_N="${BASELINE_N:-8}"
WORK=.build/contention
mkdir -p "$WORK"
JSONL="$WORK/qwen-$(date +%Y%m%d%H%M%S).jsonl"
STOP="$WORK/STOP"; READY="$WORK/READY"
C="python3 contention.py --jsonl $JSONL"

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
LOOP_PID=""; UNLOADED=0
cleanup() {
  if [ -n "$LOOP_PID" ]; then touch "$STOP"; wait "$LOOP_PID" 2>/dev/null || true; fi
  [ "$UNLOADED" = 1 ] || $C unload || true
  rm -f "$STOP" "$READY"
  if [ -n "$NAME" ]; then
    rm -f ".build/cold/$NAME"
    case "$NAME" in voicebench-cold-*) rm -rf "$HOME/Library/Caches/$NAME" ;; esac
  fi
}
trap cleanup EXIT

if [ -f "$OUT" ]; then mv "$OUT" "${OUT%.json}.prev-$(date +%Y%m%d%H%M%S).json"; fi
PWR="$(pmset -g batt)"; case "$PWR" in *"AC Power"*) ;; *) echo "WARNING: not on AC power" ;; esac

echo "== load Qwen + uncontended baseline ($BASELINE_N requests)"
$C load
$C loop --tag baseline_before --max "$BASELINE_N" --sample-s 0
"$BIN" machine-state --label before --out "$OUT"
for stage in vad asr-stream asr-final tts-phonon tts-kokoro; do
  busy=0; case " $BUSY_STAGES " in *" $stage "*) busy=1 ;; esac
  if [ "$busy" = 1 ]; then
    rm -f "$STOP" "$READY"
    $C loop --tag "busy_$stage" --stop-file "$STOP" --ready-file "$READY" --sample-s 10 &
    LOOP_PID=$!
    # Wait until the loop has finished one request, so Qwen is mid-stream when the stage starts.
    for _ in $(seq 1 240); do [ -f "$READY" ] && break; sleep 0.25; done
    [ -f "$READY" ] || { echo "Qwen loop never became ready"; exit 1; }
  fi
  echo "== $stage (qwen busy: $busy)"
  $C mark --event stage_start --stage "$stage"
  "$BIN" "$stage" --out "$OUT" --tts-dir "$TTS_DIR" "$@"
  $C mark --event stage_end --stage "$stage"
  if [ "$busy" = 1 ]; then touch "$STOP"; wait "$LOOP_PID"; LOOP_PID=""; rm -f "$STOP" "$READY"; fi
  "$BIN" machine-state --label "after_$stage" --out "$OUT"
done
echo "== uncontended Qwen again ($BASELINE_N requests)"
$C loop --tag baseline_after --max "$BASELINE_N" --sample-s 0
$C unload; UNLOADED=1
$C merge --out "$OUT"
echo "done: $OUT (raw Qwen log: $JSONL)"
