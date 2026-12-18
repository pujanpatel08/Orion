"""Embedding bench: qwen3-embedding:0.6b via /api/embed.

uv run python bench_embed.py --out ../results/embed.json [--queries 20 --batch-repeats 5]

1. cold load with options.num_ctx=2048; 2. single short query latency (median, p95);
3. batch of 32 short memory-fact sentences; 4. vector dims; 5. `ollama ps` size at num_ctx 2048;
6. unload, load once WITHOUT num_ctx, record `ollama ps` size (tests the "~5.8 GB default"
claim); 7. unload. Text below is synthetic and generic (no personal data).
"""

from __future__ import annotations

import argparse
import math
import statistics
import sys
import time

import common as cm

MODEL = "qwen3-embedding:0.6b"
EMBED_OPTIONS = {"num_ctx": 2048}
QUERIES = [
    "what kind of coffee do i like", "when is the dentist appointment", "favorite pizza place",
    "who is my manager", "what music helps me focus", "gym schedule", "allergies",
    "preferred airline seat", "what time do i wake up", "project deadline next week",
    "which editor do i use", "weekend plans", "favorite sports team", "how do i take my tea",
    "running route", "what laptop do i have", "study group members", "birthday reminders",
    "favorite podcast", "where did i park",
]
FACTS = [
    "Takes coffee black, no sugar.", "Prefers window seats on flights.",
    "Works best with lofi music on.", "Goes to the gym at 7am on weekdays.",
    "Is allergic to peanuts.", "Uses VS Code as the main editor.",
    "Supports the Knicks.", "Drinks green tea in the afternoon.",
    "Runs a 5k loop on Saturdays.", "Has a study group on Thursdays.",
    "Prefers short, direct answers.", "Dislikes phone calls before 10am.",
    "Is learning Swift this semester.", "Keeps a reading list of sci-fi novels.",
    "Likes thin-crust pizza.", "Wants reminders 30 minutes before meetings.",
    "Uses dark mode everywhere.", "Is vegetarian on weekdays.",
    "Plays guitar on Sunday evenings.", "Prefers email over text for work.",
    "Bikes to campus when it is not raining.", "Listens to a history podcast.",
    "Needs quiet focus time after lunch.", "Is saving for a new camera.",
    "Likes the thermostat at 68 degrees.", "Watches basketball on weeknights.",
    "Prefers metric units for cooking.", "Visits family on the first Sunday of the month.",
    "Keeps the phone on silent during class.", "Writes notes in Markdown.",
    "Likes trail walks in the fall.", "Prefers the 24-hour clock.",
]
assert len(FACTS) == 32 and len(QUERIES) == 20


def p95(values: list[float]) -> float:
    """Nearest-rank p95 (with 20 samples: the 19th smallest)."""
    s = sorted(values)
    return s[max(0, math.ceil(0.95 * len(s)) - 1)]


def embed(c, inp, options=None) -> dict:
    body = {"model": MODEL, "input": inp, "keep_alive": cm.KEEP_ALIVE}
    if options is not None:
        body["options"] = options
    t0 = time.perf_counter()
    r = c.post("/api/embed", json=body)
    wall = round((time.perf_counter() - t0) * 1000, 2)
    r.raise_for_status()
    j = r.json()
    return {
        "wall_ms": wall,
        "server_total_ms": cm.ns_to_ms(j.get("total_duration")),
        "load_ms": cm.ns_to_ms(j.get("load_duration")),
        "prompt_tokens": j.get("prompt_eval_count"),
        "n_vectors": len(j.get("embeddings", [])),
        "dims": len(j["embeddings"][0]) if j.get("embeddings") else None,
    }


def stats(xs: list[float]) -> dict:
    return {
        "n": len(xs),
        "median": round(statistics.median(xs), 2),
        "p95_nearest_rank": round(p95(xs), 2),
        "min": round(min(xs), 2),
        "max": round(max(xs), 2),
        "mean": round(statistics.fmean(xs), 2),
    }


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--out", required=True)
    ap.add_argument("--queries", type=int, default=20, help="single-query samples (max 20)")
    ap.add_argument("--batch-repeats", type=int, default=5)
    ap.add_argument("--skip-default-ctx", action="store_true", help="skip the no-num_ctx load")
    a = ap.parse_args()
    queries = QUERIES[: a.queries]

    with cm.make_client() as c:
        cm.require_model(c, MODEL)
        meta = cm.base_meta(c, "brain/bench_embed.py", MODEL)
        meta["settings"] = {
            "endpoint": "/api/embed",
            "options": EMBED_OPTIONS,
            "keep_alive": cm.KEEP_ALIVE,
            "single_query_samples": len(queries),
            "batch_size": len(FACTS),
            "batch_repeats": a.batch_repeats,
            "timing": "wall_ms = client wall clock per HTTP request (sequential, one at a time)",
            "server_env_OLLAMA_CONTEXT_LENGTH_launchctl": cm.run_cmd(
                ["launchctl", "getenv", "OLLAMA_CONTEXT_LENGTH"]
            ) or None,
        }
        out: dict = {"meta": meta}
        print("[embed] making sure the model is not loaded...", file=sys.stderr)
        out["pre_unload"] = cm.unload(c, MODEL)

        cold = embed(c, "warm-up query", EMBED_OPTIONS)
        out["cold_load"] = {**cold, "ps_after": cm.ps(c)}
        print(f"[embed] cold load: {cold}", file=sys.stderr)

        singles = [embed(c, q, EMBED_OPTIONS) for q in queries]
        out["single_query"] = {
            "wall_ms": stats([s["wall_ms"] for s in singles]),
            "server_total_ms": stats([s["server_total_ms"] for s in singles if s["server_total_ms"]]),
            "samples": singles,
        }
        batches = [embed(c, FACTS, EMBED_OPTIONS) for _ in range(a.batch_repeats)]
        out["batch_32"] = {
            "wall_ms": stats([b["wall_ms"] for b in batches]),
            "samples": batches,
        }
        out["dims"] = {
            "returned": singles[0]["dims"],
            "note": "Orion plans to keep the first 512 dims (client-side truncation, then "
            "re-normalize); not measured here.",
        }
        out["ps_num_ctx_2048"] = cm.ps(c)
        print(f"[embed] single={out['single_query']['wall_ms']} batch={out['batch_32']['wall_ms']}", file=sys.stderr)

        out["unload_after_2048"] = cm.unload(c, MODEL)
        if not a.skip_default_ctx:
            default = embed(c, "warm-up query", None)
            out["default_ctx_load"] = {
                **default,
                "ps": cm.ps(c),
                "note": "Same model loaded with no options (server default num_ctx). Compare "
                "ps.size_bytes with ps_num_ctx_2048 to test the ~5.8 GB research claim.",
            }
            print(f"[embed] default-ctx ps: {out['default_ctx_load']['ps']['models']}", file=sys.stderr)
            out["unload_at_end"] = cm.unload(c, MODEL)
        meta["finished"] = cm.now_iso()
    cm.write_json(a.out, out)
    print(f"[embed] wrote {a.out}", file=sys.stderr)


if __name__ == "__main__":
    main()
