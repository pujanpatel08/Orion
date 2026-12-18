"""Tiny Ollama helper for run_all.sh.

uv run python ollama_ctl.py unload MODEL...   # keep_alive 0, wait until gone from `ollama ps`
uv run python ollama_ctl.py assert-empty       # exit 1 if any model is loaded
uv run python ollama_ctl.py require MODEL...   # exit 1 if a model is not installed (never pulls)
"""

from __future__ import annotations

import sys

import common as cm


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    cmd, models = sys.argv[1], sys.argv[2:]
    with cm.make_client() as c:
        if cmd == "unload":
            ok = True
            for m in models:
                r = cm.unload(c, m)
                print(f"unload {m}: {r}")
                ok &= r["unloaded"]
            return 0 if ok else 1
        if cmd == "assert-empty":
            names = cm.loaded_names(c)
            print(cm.ps(c)["cli"])
            if names:
                print(f"NOT EMPTY: {names}", file=sys.stderr)
                return 1
            return 0
        if cmd == "require":
            missing = [m for m in models if cm.model_info(c, m) is None]
            if missing:
                print(f"missing models (run `ollama list`; this harness never pulls): {missing}", file=sys.stderr)
                return 1
            return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
