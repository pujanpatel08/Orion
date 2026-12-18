#!/usr/bin/env python3
"""LLM contention helper for run_contended.sh (M0 voice spike, throwaway). Stdlib only.

  load                    tiny /api/generate that loads the model (keep_alive 15m, num_ctx 32768)
  loop --tag T [--max N]  stream one chat prompt back to back until --stop-file exists (or N requests);
                          a thread samples `memory_pressure` and `ollama ps` every --sample-s seconds
  mark --event E          append a wall-clock event (stage_start / stage_end) to the JSONL
  unload                  keep_alive 0, then poll /api/ps until the model is gone
  merge --out FILE        summarize the JSONL into FILE's "contention" key

Every record goes to one JSONL file (--jsonl). Decode tok/s = eval_count / eval_duration (Ollama's own
timers, excludes prompt eval and load). Times are wall clock (time.time()) so the shell wrapper and the
loop agree on stage windows.
"""
import argparse, hashlib, json, os, statistics, subprocess, sys, threading, time, urllib.request
from pathlib import Path

URL = "http://127.0.0.1:11434"
MODEL = "qwen3.5:9b-nvfp4"
NUM_CTX = 32768
KEEP_ALIVE = "15m"
PROMPTS = Path(__file__).resolve().parent.parent / "eval" / "prompts.json"
PROMPT_IDX = 2  # "how would you explain recursion..." (~71 output tokens with these settings in brain/)
OPTIONS = {"temperature": 0, "seed": 1, "num_ctx": NUM_CTX}  # same as brain/common.py BASE_OPTIONS


def post(path, body, timeout=600):
    req = urllib.request.Request(URL + path, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    return urllib.request.urlopen(req, timeout=timeout)


def append(jsonl, rec):
    with open(jsonl, "a") as f:
        f.write(json.dumps(rec) + "\n")


def sh(cmd):
    return subprocess.run(cmd, capture_output=True, text=True).stdout.strip()


def api_ps():
    try:
        with urllib.request.urlopen(URL + "/api/ps", timeout=5) as r:
            ms = json.load(r).get("models", [])
        return [{k: m.get(k) for k in ("name", "size", "size_vram", "context_length", "expires_at")} for m in ms]
    except Exception as e:  # noqa: BLE001
        return f"error: {e}"


def sample(tag):
    mp = {}
    for line in sh(["memory_pressure"]).splitlines():
        if ":" in line:
            k, v = line.split(":", 1)
            if v.strip():
                mp[k.strip()] = v.strip()
    return {"type": "sample", "tag": tag, "t": time.time(), "memory_pressure": mp,
            "ollama_ps_cli": sh(["ollama", "ps"]), "api_ps": api_ps()}


def cmd_load(a):
    t0 = time.time()
    with post("/api/generate", {"model": MODEL, "prompt": "", "keep_alive": KEEP_ALIVE,
                                "options": {"num_ctx": NUM_CTX}, "stream": False}) as r:
        j = json.load(r)
    rec = {"type": "load", "t": t0, "wall_ms": round((time.time() - t0) * 1000, 1),
           "load_duration_ms": round(j.get("load_duration", 0) / 1e6, 1), "done_reason": j.get("done_reason"),
           "api_ps": api_ps()}
    append(a.jsonl, rec)
    print(json.dumps(rec), file=sys.stderr)


def one_request(messages):
    body = {"model": MODEL, "messages": messages, "stream": True, "think": False,
            "options": OPTIONS, "keep_alive": KEEP_ALIVE}
    t0 = time.time()
    t_first, text, final, err = None, [], None, None
    try:
        with post("/api/chat", body) as r:
            for line in r:
                if not line.strip():
                    continue
                j = json.loads(line)
                c = (j.get("message") or {}).get("content") or ""
                if c and t_first is None:
                    t_first = time.time()
                text.append(c)
                if j.get("done"):
                    final = j
    except Exception as e:  # noqa: BLE001
        err = str(e)
    t1 = time.time()
    f = final or {}
    ec, ed = f.get("eval_count"), f.get("eval_duration")
    return {"type": "request", "t_send": t0, "t_first": t_first, "t_done": t1,
            "ttft_ms": round((t_first - t0) * 1000, 1) if t_first else None,
            "wall_ms": round((t1 - t0) * 1000, 1), "output_tokens": ec,
            "eval_duration_ms": round(ed / 1e6, 1) if ed else None,
            "decode_tps": round(ec / (ed / 1e9), 2) if ec and ed else None,
            "prompt_tokens": f.get("prompt_eval_count"),
            "prompt_eval_ms": round(f["prompt_eval_duration"] / 1e6, 1) if f.get("prompt_eval_duration") else None,
            "load_duration_ms": round(f["load_duration"] / 1e6, 1) if f.get("load_duration") is not None else None,
            "reply_chars": len("".join(text)), "error": err}


def cmd_loop(a):
    p = json.loads(PROMPTS.read_text())
    messages = [{"role": "system", "content": p["chat_system"]}, {"role": "user", "content": p["chat_prompts"][PROMPT_IDX]}]
    stop = threading.Event()

    def sampler():
        while not stop.is_set():
            append(a.jsonl, sample(a.tag))
            stop.wait(a.sample_s)

    th = threading.Thread(target=sampler, daemon=True)
    if a.sample_s > 0:
        th.start()
    n = 0
    while True:
        if a.stop_file and os.path.exists(a.stop_file):
            break
        if a.max and n >= a.max:
            break
        rec = one_request(messages)
        rec.update(tag=a.tag, i=n)
        append(a.jsonl, rec)
        n += 1
        if n == 1 and a.ready_file:
            Path(a.ready_file).touch()
    stop.set()
    if a.sample_s > 0:
        th.join(timeout=30)
        append(a.jsonl, sample(a.tag))  # final sample
    print(f"[contention] {a.tag}: {n} requests", file=sys.stderr)


def cmd_mark(a):
    append(a.jsonl, {"type": "mark", "event": a.event, "stage": a.stage, "t": time.time()})


def cmd_unload(a):
    t0 = time.time()
    with post("/api/generate", {"model": MODEL, "keep_alive": 0}) as r:
        r.read()
    while time.time() - t0 < 60:
        ps = api_ps()
        if isinstance(ps, list) and not any(m["name"] == MODEL for m in ps):
            break
        time.sleep(0.5)
    rec = {"type": "unload", "t": t0, "wall_ms": round((time.time() - t0) * 1000, 1), "api_ps_after": api_ps()}
    append(a.jsonl, rec)
    print(json.dumps(rec), file=sys.stderr)


def stats(xs):
    xs = sorted(x for x in xs if x is not None)
    if not xs:
        return {"n": 0}
    import math
    p95 = xs[max(0, min(len(xs) - 1, math.ceil(0.95 * len(xs)) - 1))]
    return {"n": len(xs), "median": round(statistics.median(xs), 2), "p95": p95,
            "mean": round(statistics.fmean(xs), 2), "min": xs[0], "max": xs[-1]}


def cmd_merge(a):
    recs = [json.loads(l) for l in open(a.jsonl) if l.strip()]
    reqs = [r for r in recs if r["type"] == "request"]
    marks = {(r["stage"], r["event"]): r["t"] for r in recs if r["type"] == "mark"}
    out = {"model": MODEL, "ollama_version": sh(["ollama", "--version"]),
           "request": {"endpoint": "/api/chat", "stream": True, "think": False, "options": OPTIONS,
                       "keep_alive": KEEP_ALIVE, "prompt_idx": PROMPT_IDX,
                       "prompts_sha256": hashlib.sha256(PROMPTS.read_bytes()).hexdigest()},
           "decode_tps_definition": "eval_count / eval_duration from Ollama's final chunk (excludes prompt eval and load)",
           "load": [r for r in recs if r["type"] == "load"], "unload": [r for r in recs if r["type"] == "unload"]}
    groups = {}
    for tag in sorted({r["tag"] for r in reqs}):
        rs = [r for r in reqs if r["tag"] == tag]
        g = {"requests_total": len(rs), "errors": [r["error"] for r in rs if r["error"]]}
        if tag.startswith("busy_"):
            st = tag[len("busy_"):]
            t0, t1 = marks.get((st, "stage_start")), marks.get((st, "stage_end"))
            g["stage_window_s"] = round(t1 - t0, 3) if t0 and t1 else None
            inside = [r for r in rs if t0 and t1 and r["t_send"] >= t0 and r["t_done"] <= t1]
            busy = sum(max(0, min(r["t_done"], t1) - max(r["t_send"], t0)) for r in rs) if t0 and t1 else None
            dec = sum(r["eval_duration_ms"] or 0 for r in inside) / 1000
            g["selection"] = "requests that started and finished inside the voice stage's process window"
            g["duty_cycle_in_window"] = round(busy / (t1 - t0), 3) if busy is not None else None
            g["decode_time_fraction_in_window_fully_inside_reqs"] = round(dec / (t1 - t0), 3) if t0 and t1 else None
            g["first_request_started_before_stage"] = bool(rs) and t0 is not None and rs[0]["t_send"] < t0
            sel = inside
        else:
            sel = rs[1:] if tag == "baseline_before" else rs
            g["selection"] = "all requests" + (" except #0 (first after load)" if tag == "baseline_before" else "")
        g["n_used"] = len(sel)
        g["decode_tps"] = stats([r["decode_tps"] for r in sel])
        g["ttft_ms"] = stats([r["ttft_ms"] for r in sel])
        g["wall_ms"] = stats([r["wall_ms"] for r in sel])
        g["output_tokens"] = sorted({r["output_tokens"] for r in sel if r["output_tokens"] is not None})
        g["max_load_duration_ms"] = max((r["load_duration_ms"] or 0 for r in sel), default=None)
        groups[tag] = g
    out["groups"] = groups
    base = groups.get("baseline_before", {}).get("decode_tps", {}).get("median")
    out["decode_tps_delta_vs_baseline_before_pct"] = {
        t: round((g["decode_tps"]["median"] / base - 1) * 100, 1) if base and g["decode_tps"].get("median") else None
        for t, g in groups.items() if t != "baseline_before"}
    out["samples"] = [{k: s[k] for k in ("tag", "t")} | {
        "free_pct": s["memory_pressure"].get("System-wide memory free percentage"),
        "swapouts": s["memory_pressure"].get("Swapouts"), "pages_free": s["memory_pressure"].get("Pages free"),
        "compressor_pages": s["memory_pressure"].get("Pages used by compressor"),
        "ollama_ps_cli": s["ollama_ps_cli"], "api_ps": s["api_ps"]} for s in recs if s["type"] == "sample"]
    out["marks"] = [r for r in recs if r["type"] == "mark"]
    out["raw_jsonl"] = os.path.relpath(a.jsonl, Path(__file__).resolve().parent)
    root = json.loads(Path(a.out).read_text()) if Path(a.out).exists() else {}
    root["contention"] = out
    Path(a.out).write_text(json.dumps(root, indent=2, sort_keys=True))
    print(json.dumps({t: g["decode_tps"] for t, g in groups.items()}, indent=1), file=sys.stderr)


ap = argparse.ArgumentParser()
ap.add_argument("cmd", choices=["load", "loop", "mark", "unload", "merge"])
ap.add_argument("--jsonl", required=True)
ap.add_argument("--tag", default="loop")
ap.add_argument("--max", type=int, default=0)
ap.add_argument("--stop-file")
ap.add_argument("--ready-file")
ap.add_argument("--sample-s", type=float, default=10)
ap.add_argument("--event")
ap.add_argument("--stage")
ap.add_argument("--out")
a = ap.parse_args()
{"load": cmd_load, "loop": cmd_loop, "mark": cmd_mark, "unload": cmd_unload, "merge": cmd_merge}[a.cmd](a)
