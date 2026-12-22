#!/bin/bash
# Usage: scripts/sync-brain.sh debug|release
# Syncs the brain's venv into the app's data directory and checks it imports.
set -euo pipefail
mode="${1:-}"
case "$mode" in
  debug)   VENV="$HOME/Library/Application Support/Orion-Debug/brain/.venv"; extra=() ;;
  release) VENV="$HOME/Library/Application Support/Orion/brain/.venv"; extra=(--no-editable --reinstall-package orion-brain) ;;
  *) echo "usage: $0 debug|release" >&2; exit 2 ;;
esac
UV=""
for c in /opt/homebrew/bin/uv "$HOME/.local/bin/uv" /usr/local/bin/uv; do
  if [ -x "$c" ]; then UV="$c"; break; fi
done
[ -n "$UV" ] || { echo "uv not found" >&2; exit 1; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$(dirname "$VENV")"
UV_PROJECT_ENVIRONMENT="$VENV" "$UV" sync --project "$ROOT/brain" --frozen --no-dev --python 3.14 ${extra[@]+"${extra[@]}"}
v="$("$VENV/bin/python" -I -c 'import orion_brain; print(orion_brain.__version__)')"
[ "$v" = "0.1.0" ] || { echo "unexpected brain version: $v" >&2; exit 1; }
# The version never changes, so it can't show a stale copy: compare the installed files with the source.
if [ "$mode" = release ]; then
  PKG="$("$VENV/bin/python" -I -c 'import orion_brain, os; print(os.path.dirname(orion_brain.__file__))')"
  diff -rq -x __pycache__ "$ROOT/brain/src/orion_brain" "$PKG" >&2 \
    || { echo "installed brain differs from the source" >&2; exit 1; }
fi
echo "$v"
