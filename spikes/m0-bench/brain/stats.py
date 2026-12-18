"""Latency summary over ALL runs of bench_tools / bench_chat outputs (prints, writes nothing).

uv run python stats.py ../results/brain-*-tools.json ../results/brain-*-chat.json
Median and nearest-rank p95; records with an error are excluded and counted.
"""

from __future__ import annotations

import json
import math
import statistics
import sys
from pathlib import Path

FIELDS = {
    "tools": ["ttft_ms", "t_tool_ms", "total_ms", "decode_tps", "thinking_chars"],
    "chat": ["ttft_ms", "first_sentence_ms", "total_ms", "decode_tps"],
}


def summary(xs: list[float]) -> str:
    if not xs:
        return "n=0"
    s = sorted(xs)
    p95 = s[max(0, math.ceil(0.95 * len(s)) - 1)]
    return f"n={len(s):>3} median={statistics.median(s):>9.1f} p95={p95:>9.1f} max={s[-1]:>9.1f}"


def main() -> None:
    for path in sys.argv[1:]:
        d = json.loads(Path(path).read_text())
        kind = "chat" if d["meta"]["harness"].endswith("bench_chat.py") else "tools"
        recs = d["records"]
        ok = [r for r in recs if not r.get("error")]
        print(f"== {Path(path).name} ({d['meta']['model']}, {kind}, errors={len(recs) - len(ok)})")
        groups = {"all": ok}
        if kind == "tools":
            groups["prefix_cached"] = [r for r in ok if (r.get("ollama", {}).get("prompt_cached_tokens") or 0) > 0]
            groups["prefix_uncached"] = [r for r in ok if not (r.get("ollama", {}).get("prompt_cached_tokens") or 0)]
        for name, rs in groups.items():
            if not rs:
                continue
            print(f"  [{name}]")
            for f in FIELDS[kind]:
                print(f"    {f:<18} {summary([r[f] for r in rs if r.get(f) is not None])}")


if __name__ == "__main__":
    main()
