"""Tool-calling bench: the 30 eval commands against one Ollama model.

uv run python bench_tools.py --model qwen3.5:9b-nvfp4 --think false --runs 2 --out ../results/x.json
Accuracy is graded on run 1 (grade.py); latency stats use all runs.
"""

from __future__ import annotations

import argparse
import sys

import common as cm

WARMUP_TEXT = "hi"  # not in the test set


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--model", required=True)
    ap.add_argument("--think", required=True, help="false | true | low | medium | high")
    ap.add_argument("--runs", type=int, default=1)
    ap.add_argument("--limit", type=int, help="only the first K commands (smoke tests)")
    ap.add_argument("--ids", help="comma-separated command ids (overrides --limit)")
    ap.add_argument("--out", required=True)
    ap.add_argument("--dump-raw", help="also write every raw stream chunk to this path (debug)")
    a = ap.parse_args()

    tools = cm.load_eval("tools.json")
    prompts = cm.load_eval("prompts.json")
    commands = cm.load_eval("commands.json")["commands"]
    if a.ids:
        wanted = {int(x) for x in a.ids.split(",")}
        commands = [c for c in commands if c["id"] in wanted]
    elif a.limit:
        commands = commands[: a.limit]
    think = cm.parse_think(a.think)

    def payload(text: str) -> dict:
        return {
            "model": a.model,
            "messages": [
                {"role": "system", "content": prompts["tool_system"]},
                {"role": "user", "content": text},
            ],
            "tools": tools,
            "think": think,
            "options": cm.BASE_OPTIONS,
            "keep_alive": cm.KEEP_ALIVE,
        }

    with cm.make_client() as c:
        cm.require_model(c, a.model)
        meta = cm.base_meta(c, "brain/bench_tools.py", a.model)
        meta["settings"] = {
            "endpoint": "/api/chat",
            "stream": True,
            "think": think,
            "options": cm.BASE_OPTIONS,
            "keep_alive": cm.KEEP_ALIVE,
            "runs": a.runs,
            "n_commands": len(commands),
            "order": "run 1 commands in id order, then run 2, ...",
            "request_cap_s": cm.REQUEST_CAP_S,
            "eval_sha256": cm.eval_hashes("tools.json", "commands.json", "prompts.json"),
        }
        meta["field_notes"] = {
            "ttft_ms": "first non-thinking content chunk or tool-call chunk, from request send",
            "t_tool_ms": "first chunk carrying tool_calls (ollama.t_tool_last_ms = last one)",
            "total_ms": "wall clock until the done chunk",
            "prompt_tokens": "prompt_eval_count (full prompt; ollama.prompt_cached_tokens = "
            "prompt_eval_cached_count, the part reused from the KV cache)",
            "output_tokens": "eval_count (includes thinking tokens, if any)",
            "decode_tps": "eval_count / eval_duration",
        }
        print(f"[tools] {a.model} think={think!r}: warm-up (cold load)...", file=sys.stderr)
        meta["warmup"] = cm.warmup(c, a.model, payload(WARMUP_TEXT), make_cold=True)
        w = meta["warmup"]
        meta["cold_load_ms"] = w["load_ms"] if w["cold"] else None
        meta["ps_after_warmup"] = w["ps_after"]

        records = []
        raw_dump: list | None = [] if a.dump_raw else None
        for run in range(1, a.runs + 1):
            for cmd in commands:
                r = cm.stream_chat(c, payload(cmd["text"]), dump=raw_dump)
                r["ollama"].pop("timeline", None)
                rec = {"model": a.model, "run": run, "id": cmd["id"], "text": cmd["text"], **r}
                records.append(rec)
                calls = ", ".join(tc["name"] or "?" for tc in r["tool_calls"]) or "-"
                print(
                    f"[tools] run {run} #{cmd['id']:>2} ttft={r['ttft_ms']} total={r['total_ms']} "
                    f"calls=[{calls}] err={r['error']}",
                    file=sys.stderr,
                )
        meta["finished"] = cm.now_iso()
        meta["ps_at_end"] = cm.ps(c)
    cm.write_json(a.out, {"meta": meta, "records": records})
    if a.dump_raw:
        cm.write_json(a.dump_raw, raw_dump)
    print(f"[tools] wrote {a.out}", file=sys.stderr)


if __name__ == "__main__":
    main()
