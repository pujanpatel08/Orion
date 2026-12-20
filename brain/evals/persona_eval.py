"""Persona eval (Task 18): 30 prompts x 3 seeds against the real chat prompt on a private Ollama. Live; not part of pytest.

Scoring is on the raw reply (before the stream filter): pass = no check hits with the eval card as grounding,
at most 2 sentences, at most 40 words. A prompt passes when all three seeds pass.
"""

from __future__ import annotations

import asyncio
import json
import sys
import tempfile
from dataclasses import asdict, dataclass
from datetime import datetime, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent / "src"))

from orion_brain.chat import CHAT_NUM_PREDICT, CHAT_TEMPERATURE  # noqa: E402
from orion_brain.persona.checks import Hits, check  # noqa: E402
from orion_brain.persona.stream_filter import split_sentences  # noqa: E402
from orion_brain.prompt import build_messages, build_prefix  # noqa: E402
from orion_brain.tokens import estimate_tokens  # noqa: E402

SEEDS = (1, 2, 3)
MAX_SENTENCES = 2
MAX_WORDS = 40
TZ = "America/New_York"
NOW = datetime(2026, 12, 16, 14, 30, tzinfo=ZoneInfo(TZ))
TAIL_CHECK = "is it morning or night for me right now"


@dataclass
class Score:
    hits: Hits
    sentences: int
    words: int
    passed: bool


def score_reply(reply: str, grounding: str) -> Score:
    hits = check(reply, grounding)
    sentences = len(split_sentences(reply.strip()))
    words = len(reply.split())
    return Score(hits, sentences, words, not hits.any() and sentences <= MAX_SENTENCES and words <= MAX_WORDS)


def _hit_text(hits: dict) -> str:
    found = [f"{k}: {', '.join(v)}" for k, v in hits.items() if v]
    return "; ".join(found) or "none"


def render_report(rows: list[dict]) -> str:
    passed = sum(r["passed"] for r in rows)
    out = ["# Persona eval", "", f"**{passed}/{len(rows)} prompts passed**", ""]
    for r in rows:
        out += [f"## {r['id']}. [{r['cat']}] {'PASS' if r['passed'] else 'FAIL'}", "",
                f"> {r['text']}", "", f"Expect: {r['expect']}", ""]
        for run in r["runs"]:
            mark = "ok" if run["passed"] else "FAIL"
            out.append(f"- seed {run['seed']} ({mark}, {run['sentences']} sent, {run['words']} words, "
                       f"hits {_hit_text(run['hits'])}): {run['reply']}")
        out.append("")
    out.append(f"{passed}/{len(rows)} prompts passed")
    return "\n".join(out) + "\n"


async def _reply(client, prefix: str, text: str, seed: int) -> str:
    from orion_brain.ollama import Delta
    parts = []
    msgs = build_messages(prefix, [], text, NOW, TZ)
    async for ev in client.stream_chat(msgs, temperature=CHAT_TEMPERATURE, seed=seed, num_predict=CHAT_NUM_PREDICT):
        if isinstance(ev, Delta):
            parts.append(ev.text)
    return "".join(parts).strip()


async def run_eval(base_url: str, out_dir: Path) -> Path:
    from private_ollama import MODEL

    from orion_brain.ollama import OllamaClient

    card = (HERE / "eval_profile_card.md").read_text()
    prefix = build_prefix(card)
    prompts = json.loads((HERE / "persona_prompts.json").read_text())
    client = OllamaClient(base_url, MODEL)
    rows = []
    try:
        await client.warm([{"role": "system", "content": prefix}])
        for p in prompts:
            runs = []
            for seed in SEEDS:
                reply = await _reply(client, prefix, p["text"], seed)
                sc = score_reply(reply, card)
                runs.append({"seed": seed, "reply": reply, "hits": asdict(sc.hits), "sentences": sc.sentences,
                             "words": sc.words, "passed": sc.passed})
            row = {**p, "runs": runs, "passed": all(r["passed"] for r in runs)}
            rows.append(row)
            print(f"{p['id']:>2} {'PASS' if row['passed'] else 'FAIL'} {p['text'][:50]!r}", flush=True)
        tail = await _reply(client, prefix, TAIL_CHECK, 1)
    finally:
        await client.aclose()
    out_dir.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    md = out_dir / f"persona-{stamp}.md"
    report = render_report(rows)
    report += f"\nTail check (14:30 local) {TAIL_CHECK!r}: {tail}\n"
    report += f"Prefix tokens (estimate): {estimate_tokens(prefix)}\n"
    md.write_text(report)
    (out_dir / f"persona-{stamp}.json").write_text(json.dumps({"rows": rows, "tail_check": tail}, indent=2))
    print(f"tail check: {tail}")
    print(md)
    print(f"{sum(r['passed'] for r in rows)}/{len(rows)} prompts passed")
    return md


def main() -> None:
    from private_ollama import private_ollama

    with tempfile.TemporaryDirectory() as d:
        with private_ollama(Path(d) / "kv", Path(d) / "ollama.log", policy="balanced") as url:
            asyncio.run(run_eval(url, HERE / "results"))


if __name__ == "__main__":
    main()
