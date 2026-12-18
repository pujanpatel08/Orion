#!/usr/bin/env bash
# M0 spike: full Apple on-device Foundation Models benchmark (tools x2 runs, then chat x2 runs).
# Run alone: other model benchmarks running at the same time skew the timings.
# Writes ../results/applefm-tools.json, ../results/applefm-chat.json and
# ../results/applefm-machine-state.txt (machine state before and after).
set -euo pipefail
cd "$(dirname "$0")"
RESULTS="$(cd .. && pwd)/results"
STATE="$RESULTS/applefm-machine-state.txt"
mkdir -p "$RESULTS"

machine_state() {
  echo "=== $1"
  echo "date: $(date '+%Y-%m-%dT%H:%M:%S%z')"
  echo "--- pmset -g batt"
  pmset -g batt | sed -E 's/ *\(id=[0-9]+\)//'
  echo "--- memory_pressure"
  memory_pressure | grep -i "System-wide memory free percentage" || echo "(no summary line)"
  echo "--- top 5 processes by CPU (second sample of top -l 2)"
  top -l 2 -o cpu -n 5 -stats pid,command,cpu | awk '/^PID/{n++} n==2' 
  echo
}

swift build -c release
BIN="$(swift build -c release --show-bin-path)/afmbench"

machine_state "before" > "$STATE"
"$BIN" tools --runs 2 --out "$RESULTS/applefm-tools.json"
"$BIN" chat --runs 2 --out "$RESULTS/applefm-chat.json"
machine_state "after" >> "$STATE"
echo "machine state: $STATE"
