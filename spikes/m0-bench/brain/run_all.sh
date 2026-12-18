#!/usr/bin/env bash
# Full M0 brain benchmark. Run alone (no other benchmarks, builds or heavy apps), on AC power.
#   ./run_all.sh            (from anywhere)
# Env overrides: RUNS (default 2), RESULTS (default ../results), ALLOW_OTHER_MODELS=1.
# Never pulls models. Unloads each model before the next so they never co-reside.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
RESULTS="${RESULTS:-$HERE/../results}"
RUNS="${RUNS:-2}"
QWEN="qwen3.5:9b-nvfp4"
GPTOSS="gpt-oss:20b"
EMBED="qwen3-embedding:0.6b"
STATE="$RESULTS/brain-machine-state.txt"
cd "$HERE"
mkdir -p "$RESULTS"
py() { uv run --project "$HERE" python "$@"; }

machine_state() {
  {
    echo "=== $1: $(date '+%Y-%m-%dT%H:%M:%S%z')"
    echo "--- pmset -g batt"; pmset -g batt
    echo "--- cpu"; sysctl -n machdep.cpu.brand_string; sysctl -n hw.memsize
    echo "--- memory_pressure"; memory_pressure | tail -1
    echo "--- ollama --version"; ollama --version 2>&1
    echo "--- ollama ps"; ollama ps
    echo "--- top 5 CPU processes"; ps -Aceo pid,pcpu,pmem,comm -r | head -6 || true  # head closes early -> SIGPIPE under pipefail
    echo
  } >> "$STATE"
}

: > "$STATE"
machine_state "start"
py ollama_ctl.py require "$QWEN" "$GPTOSS" "$EMBED"
py ollama_ctl.py unload "$QWEN" "$GPTOSS" "$EMBED"
if ! py ollama_ctl.py assert-empty; then
  [[ "${ALLOW_OTHER_MODELS:-0}" == 1 ]] || { echo "Other models are loaded; stop them or set ALLOW_OTHER_MODELS=1" >&2; exit 1; }
fi
grep -q "AC Power" <(pmset -g batt) || echo "WARNING: not on AC power; numbers may be throttled" >&2

bench_model() {  # model think slug
  local model="$1" think="$2" slug="$3"
  echo "### $model (think=$think)" >&2
  py bench_tools.py --model "$model" --think "$think" --runs "$RUNS" --out "$RESULTS/brain-$slug-tools.json"
  py bench_chat.py --model "$model" --think "$think" --runs "$RUNS" --out "$RESULTS/brain-$slug-chat.json"
  py grade.py "$RESULTS/brain-$slug-tools.json" "$RESULTS/grade-$slug.json"
  py ollama_ctl.py unload "$model"
  py ollama_ctl.py assert-empty
}

bench_model "$QWEN" false "qwen3.5-9b"
bench_model "$GPTOSS" low "gpt-oss-20b"
py bench_embed.py --out "$RESULTS/embed.json"
py ollama_ctl.py assert-empty
machine_state "end"
py stats.py "$RESULTS"/brain-*-tools.json "$RESULTS"/brain-*-chat.json
echo "done: $RESULTS" >&2
