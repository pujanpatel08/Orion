"""Chat bench: the 5 persona prompts, time to first word and first sentence.

uv run python bench_chat.py --model qwen3.5:9b-nvfp4 --think false --runs 2 --out ../results/x.json
"""

from __future__ import annotations

import argparse
import re
import sys

import common as cm

WARMUP_TEXT = "hi"  # not in the test set
SENTENCE_END = re.compile(r"[.!?](?=\s)")
WORDS_FOR_FIRST_CHUNK = 12


def first_sentence(timeline: list, text: str, total_ms: float | None) -> tuple[float | None, str]:
    """Time the visible reply first contains '.', '!' or '?' followed by whitespace, or 12
    completed words (a word counts once whitespace follows it). '.', '!' or '?' at the very end
    of the reply counts when the done chunk arrives. Never satisfied -> None."""
    for t, n in timeline:
        so_far = text[:n]
        if SENTENCE_END.search(so_far):
            return t, "punct+space"
        if len(re.findall(r"\S+(?=\s)", so_far)) >= WORDS_FOR_FIRST_CHUNK:
            return t, "12_words"
    stripped = text.rstrip()
    if stripped and stripped[-1] in ".!?":
        return total_ms, "punct_at_end"
    if len(text.split()) >= WORDS_FOR_FIRST_CHUNK:
        return total_ms, "12_words_at_end"
    return None, "no_boundary"


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--model", required=True)
    ap.add_argument("--think", required=True, help="false | true | low | medium | high")
    ap.add_argument("--runs", type=int, default=1)
    ap.add_argument("--limit", type=int, help="only the first K prompts (smoke tests)")
    ap.add_argument("--out", required=True)
    a = ap.parse_args()

    prompts = cm.load_eval("prompts.json")
    chat_prompts = prompts["chat_prompts"][: a.limit] if a.limit else prompts["chat_prompts"]
    think = cm.parse_think(a.think)

    def payload(text: str) -> dict:
        return {
            "model": a.model,
            "messages": [
                {"role": "system", "content": prompts["chat_system"]},
                {"role": "user", "content": text},
            ],
            "think": think,
            "options": cm.BASE_OPTIONS,
            "keep_alive": cm.KEEP_ALIVE,
        }

    with cm.make_client() as c:
        cm.require_model(c, a.model)
        meta = cm.base_meta(c, "brain/bench_chat.py", a.model)
        meta["settings"] = {
            "endpoint": "/api/chat",
            "stream": True,
            "tools": None,
            "think": think,
            "options": cm.BASE_OPTIONS,
            "keep_alive": cm.KEEP_ALIVE,
            "runs": a.runs,
            "n_prompts": len(chat_prompts),
            "request_cap_s": cm.REQUEST_CAP_S,
            "eval_sha256": cm.eval_hashes("prompts.json"),
        }
        meta["field_notes"] = {
            "ttft_ms": "first non-thinking content chunk (may be whitespace; see "
            "ollama.t_first_nonspace_ms)",
            "first_sentence_ms": "first time the visible reply contains . ! or ? followed by "
            "whitespace, or 12 completed words; punctuation at the very end counts at the done "
            "chunk; null if never satisfied (first_sentence_rule says which rule fired)",
            "output_tokens": "eval_count (includes thinking tokens, if any)",
        }
        print(f"[chat] {a.model} think={think!r}: warm-up...", file=sys.stderr)
        # Not forced cold: in run_all.sh this follows bench_tools with the model still loaded.
        meta["warmup"] = cm.warmup(c, a.model, payload(WARMUP_TEXT), make_cold=False)
        meta["ps_after_warmup"] = meta["warmup"]["ps_after"]

        records = []
        for run in range(1, a.runs + 1):
            for idx, text in enumerate(chat_prompts):
                r = cm.stream_chat(c, payload(text))
                extra = r["ollama"]
                fs_ms, rule = first_sentence(extra.pop("timeline"), r["content"], r["total_ms"])
                extra["first_sentence_rule"] = rule
                if r["tool_calls"]:
                    extra["unexpected_tool_calls"] = r["tool_calls"]
                extra["thinking_chars"] = r["thinking_chars"]
                extra["prompt_tokens"] = r["prompt_tokens"]
                records.append(
                    {
                        "model": a.model,
                        "run": run,
                        "prompt_idx": idx,
                        "prompt": text,
                        "ttft_ms": r["ttft_ms"],
                        "first_sentence_ms": fs_ms,
                        "total_ms": r["total_ms"],
                        "output_tokens": r["output_tokens"],
                        "decode_tps": r["decode_tps"],
                        "reply": r["content"],
                        "error": r["error"],
                        "ollama": extra,
                    }
                )
                print(
                    f"[chat] run {run} p{idx} ttft={r['ttft_ms']} first_sentence={fs_ms} "
                    f"total={r['total_ms']} err={r['error']}",
                    file=sys.stderr,
                )
        meta["finished"] = cm.now_iso()
        meta["ps_at_end"] = cm.ps(c)
    cm.write_json(a.out, {"meta": meta, "records": records})
    print(f"[chat] wrote {a.out}", file=sys.stderr)


if __name__ == "__main__":
    main()
