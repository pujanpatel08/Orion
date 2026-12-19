"""Lean vs balanced KV cache policy: TTFT after idle pauses on the private Ollama. Live; not part of pytest."""

from __future__ import annotations

import asyncio
import json
import statistics
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent / "src"))

from private_ollama import MODEL, private_ollama  # noqa: E402

from orion_brain.chat import CHAT_NUM_PREDICT, CHAT_TEMPERATURE  # noqa: E402
from orion_brain.ollama import Done, OllamaClient  # noqa: E402
from orion_brain.prompt import build_messages, build_prefix  # noqa: E402

QUESTIONS = ["is 91 prime", "whats the capital of australia", "how many tablespoons in a quarter cup",
             "tabs or spaces, pick one", "what are you up to"]
PAUSE_S = 35


async def run_policy(policy: str, tmp: Path, prefix: str) -> dict:
    with private_ollama(tmp / f"kv-{policy}", tmp / f"ollama-{policy}.log", policy) as url:
        client = OllamaClient(url, MODEL)
        turns = []
        try:
            await client.warm([{"role": "system", "content": prefix}])
            for q in QUESTIONS:
                await asyncio.sleep(PAUSE_S)
                now = datetime.now().astimezone()
                msgs = build_messages(prefix, [], q, now, "America/New_York")
                stats = None
                # Same options as the chat service (Task 14).
                async for ev in client.stream_chat(msgs, temperature=CHAT_TEMPERATURE, num_predict=CHAT_NUM_PREDICT):
                    if isinstance(ev, Done):
                        stats = ev.stats
                if stats is None:
                    raise RuntimeError(f"no final stats from the private server for {q!r}")
                await asyncio.sleep(PAUSE_S)
                resident = await client.resident_bytes()
                turns.append({"question": q, "ttft_ms": stats.ttft_ms, "prompt_tokens": stats.prompt_tokens,
                              "cached_tokens": stats.cached_tokens, "resident_bytes": resident})
                print(f"  {policy} {q!r}: ttft={stats.ttft_ms} cached={stats.cached_tokens}/{stats.prompt_tokens} "
                      f"resident={resident}", flush=True)
        finally:
            await client.aclose()
    ttfts = [t["ttft_ms"] for t in turns if t["ttft_ms"] is not None]
    return {"policy": policy, "turns": turns, "median_ttft_ms": statistics.median(ttfts), "max_ttft_ms": max(ttfts)}


async def main() -> None:
    prefix = build_prefix((HERE / "eval_profile_card.md").read_text())
    out = {"model": MODEL, "pause_s": PAUSE_S, "prefix_tokens": -(-len(prefix) * 2 // 7), "policies": []}
    with tempfile.TemporaryDirectory() as d:
        for policy in ("lean", "balanced"):
            print(f"policy {policy}", flush=True)
            out["policies"].append(await run_policy(policy, Path(d), prefix))
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    res = HERE / "results"
    res.mkdir(exist_ok=True)
    (res / f"cache-policy-{stamp}.json").write_text(json.dumps(out, indent=2))
    print(f"{'policy':10} {'median ms':>10} {'max ms':>10}")
    for p in out["policies"]:
        print(f"{p['policy']:10} {p['median_ttft_ms']:>10} {p['max_ttft_ms']:>10}")


if __name__ == "__main__":
    asyncio.run(main())
