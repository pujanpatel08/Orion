"""Shared helpers for the M0 brain benchmark. Throwaway spike code, not product code."""

from __future__ import annotations

import datetime as dt
import hashlib
import json
import re
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

import httpx

OLLAMA_URL = "http://127.0.0.1:11434"
HERE = Path(__file__).resolve().parent
EVAL_DIR = HERE.parent / "eval"
NUM_CTX = 32768
BASE_OPTIONS: dict[str, Any] = {"temperature": 0, "seed": 1, "num_ctx": NUM_CTX}
KEEP_ALIVE = "30m"
REQUEST_CAP_S = 300.0  # hard wall-clock cap per request; hitting it is recorded as an error


def load_eval(name: str) -> Any:
    return json.loads((EVAL_DIR / name).read_text())


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def eval_hashes(*names: str) -> dict[str, str]:
    return {n: sha256_file(EVAL_DIR / n) for n in names}


def parse_think(value: str) -> bool | str:
    v = value.strip().lower()
    if v in ("false", "off", "no", "0"):
        return False
    if v in ("true", "on", "yes", "1"):
        return True
    return v  # "low" / "medium" / "high" (gpt-oss cannot fully disable thinking)


def now_iso() -> str:
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


def run_cmd(args: list[str], timeout: float = 30) -> str:
    try:
        p = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
        return (p.stdout + p.stderr).strip()
    except Exception as e:  # noqa: BLE001 - spike: record, never crash on a side measurement
        return f"<error running {args[0]}: {e}>"


def power_source() -> dict[str, Any]:
    raw = run_cmd(["pmset", "-g", "batt"])
    src = re.search(r"Now drawing from '([^']+)'", raw)
    pct = re.search(r"(\d+)%", raw)
    return {
        "source": src.group(1) if src else None,
        "battery_pct": int(pct.group(1)) if pct else None,
        "raw": raw,
    }


def make_client() -> httpx.Client:
    return httpx.Client(
        base_url=OLLAMA_URL,
        timeout=httpx.Timeout(connect=5.0, read=REQUEST_CAP_S, write=30.0, pool=5.0),
    )


def ollama_version(c: httpx.Client) -> str | None:
    try:
        return c.get("/api/version").json().get("version")
    except Exception:  # noqa: BLE001
        return None


def model_info(c: httpx.Client, model: str) -> dict[str, Any] | None:
    """Entry from /api/tags (digest, size, quantization...) or None if not installed."""
    for m in c.get("/api/tags").json().get("models", []):
        if model in (m.get("name"), m.get("model")):
            return {k: m.get(k) for k in ("name", "digest", "size", "modified_at", "details")}
    return None


def require_model(c: httpx.Client, model: str) -> dict[str, Any]:
    info = model_info(c, model)
    if info is None:
        sys.exit(f"model {model!r} is not installed (`ollama list`). This harness never pulls.")
    return info


def ps(c: httpx.Client) -> dict[str, Any]:
    """`ollama ps` as JSON (from /api/ps) plus the CLI text, for the record."""
    models = []
    for m in c.get("/api/ps").json().get("models", []):
        size, vram = m.get("size"), m.get("size_vram")
        models.append(
            {
                "name": m.get("name"),
                "size_bytes": size,
                "size_gb": round(size / 1e9, 2) if size else None,
                "size_vram_bytes": vram,
                "gpu_pct": round(100 * vram / size, 1) if size and vram is not None else None,
                "context_length": m.get("context_length"),
                "expires_at": m.get("expires_at"),
            }
        )
    return {"models": models, "cli": run_cmd(["ollama", "ps"])}


def loaded_names(c: httpx.Client) -> list[str]:
    return [m.get("name") for m in c.get("/api/ps").json().get("models", [])]


def unload(c: httpx.Client, model: str, wait_s: float = 60.0) -> dict[str, Any]:
    """Unload with a keep_alive=0 request, then poll /api/ps until it is gone.

    Falls back to `ollama stop` if the request is refused (e.g. an embedding-only model).
    """
    if model not in loaded_names(c):
        return {"was_loaded": False, "unloaded": True, "method": None}
    method = "api/generate keep_alive=0"
    try:
        r = c.post("/api/generate", json={"model": model, "keep_alive": 0}, timeout=60)
        if r.status_code != 200:
            method = f"ollama stop (generate returned {r.status_code})"
            run_cmd(["ollama", "stop", model], timeout=60)
    except Exception as e:  # noqa: BLE001
        method = f"ollama stop (generate failed: {e})"
        run_cmd(["ollama", "stop", model], timeout=60)
    deadline = time.monotonic() + wait_s
    while time.monotonic() < deadline:
        if model not in loaded_names(c):
            return {"was_loaded": True, "unloaded": True, "method": method}
        time.sleep(0.5)
    return {"was_loaded": True, "unloaded": False, "method": method}


def ns_to_ms(v: Any) -> float | None:
    return round(v / 1e6, 1) if isinstance(v, (int, float)) else None


def tps(count: Any, duration_ns: Any) -> float | None:
    if isinstance(count, (int, float)) and isinstance(duration_ns, (int, float)) and duration_ns > 0:
        return round(count / (duration_ns / 1e9), 2)
    return None


def split_think_tags(raw: str) -> tuple[str, str, bool]:
    """Separate <think>...</think> that leaked into `content` (safety net; should not happen
    when Ollama parses thinking itself). Returns (visible, thinking, tags_seen)."""
    if "</think>" in raw:
        before, _, after = raw.rpartition("</think>")
        return after, before.replace("<think>", ""), True
    head = raw.lstrip()
    if head.startswith("<think>"):
        return "", head[len("<think>"):], True
    if head and "<think>".startswith(head):  # partial tag still arriving
        return "", "", True
    return raw, "", False


def normalize_tool_calls(raw_calls: list[Any]) -> tuple[list[dict[str, Any]], list[str]]:
    """Ollama tool_calls -> [{"name", "arguments": dict}]. Arguments that arrive as a JSON
    string are decoded; undecodable strings are kept as-is and reported."""
    out, problems = [], []
    for tc in raw_calls:
        fn = tc.get("function", tc) if isinstance(tc, dict) else {}
        args = fn.get("arguments", {})
        if isinstance(args, str):
            try:
                args = json.loads(args) if args.strip() else {}
            except json.JSONDecodeError:
                problems.append(f"undecodable arguments for {fn.get('name')}")
        out.append({"name": fn.get("name"), "arguments": args})
    return out, problems


def stream_chat(c: httpx.Client, payload: dict[str, Any], dump: list | None = None) -> dict[str, Any]:
    """POST /api/chat with stream=true and time it.

    Times are ms from just before the request is sent. ttft = first non-thinking content or
    tool call. Thinking (message.thinking, or <think> tags leaking into content) is excluded
    from content and from ttft.
    """
    payload = {**payload, "stream": True}
    res: dict[str, Any] = {
        "content": "",
        "tool_calls": [],
        "ttft_ms": None,
        "t_tool_ms": None,
        "total_ms": None,
        "prompt_tokens": None,
        "output_tokens": None,
        "decode_tps": None,
        "thinking_chars": 0,
        "error": None,
    }
    extra: dict[str, Any] = {
        "t_first_chunk_ms": None,
        "t_first_thinking_ms": None,
        "t_first_nonspace_ms": None,
        "t_tool_last_ms": None,
        "think_tags_in_content": False,
        "n_chunks": 0,
        "timeline": [],  # (t_ms, visible_len) after each chunk with visible content
    }
    raw_content, thinking, raw_calls = "", "", []
    final: dict[str, Any] = {}
    t0 = time.perf_counter()

    def ms() -> float:
        return round((time.perf_counter() - t0) * 1000, 1)

    try:
        with c.stream("POST", "/api/chat", json=payload) as r:
            if r.status_code != 200:
                r.read()
                raise RuntimeError(f"HTTP {r.status_code}: {r.text[:500]}")
            for line in r.iter_lines():
                if not line.strip():
                    continue
                t = ms()
                if t > REQUEST_CAP_S * 1000:
                    raise TimeoutError(f"request exceeded {REQUEST_CAP_S:.0f} s cap")
                chunk = json.loads(line)
                if dump is not None:
                    dump.append({"t_ms": t, "chunk": chunk})
                if chunk.get("error"):
                    raise RuntimeError(f"ollama error: {chunk['error']}")
                extra["n_chunks"] += 1
                if extra["t_first_chunk_ms"] is None:
                    extra["t_first_chunk_ms"] = t
                msg = chunk.get("message") or {}
                if msg.get("thinking"):
                    thinking += msg["thinking"]
                    if extra["t_first_thinking_ms"] is None:
                        extra["t_first_thinking_ms"] = t
                if msg.get("content"):
                    raw_content += msg["content"]
                    visible, _, tags = split_think_tags(raw_content)
                    extra["think_tags_in_content"] |= tags
                    if visible:
                        extra["timeline"].append((t, len(visible)))
                        if res["ttft_ms"] is None:
                            res["ttft_ms"] = t
                        if extra["t_first_nonspace_ms"] is None and visible.strip():
                            extra["t_first_nonspace_ms"] = t
                if msg.get("tool_calls"):
                    raw_calls.extend(msg["tool_calls"])
                    if res["t_tool_ms"] is None:
                        res["t_tool_ms"] = t
                    extra["t_tool_last_ms"] = t
                    if res["ttft_ms"] is None:
                        res["ttft_ms"] = t
                if chunk.get("done"):
                    final = chunk
                    res["total_ms"] = t
                    break
    except Exception as e:  # noqa: BLE001 - record the failure, keep benchmarking
        res["error"] = f"{type(e).__name__}: {e}"
        res["total_ms"] = res["total_ms"] or ms()

    visible, leaked_thinking, _ = split_think_tags(raw_content)
    res["content"] = visible
    res["thinking_chars"] = len(thinking) + len(leaked_thinking)
    res["tool_calls"], problems = normalize_tool_calls(raw_calls)
    if problems:
        extra["tool_call_problems"] = problems
    if final:
        res["prompt_tokens"] = final.get("prompt_eval_count")
        res["output_tokens"] = final.get("eval_count")
        res["decode_tps"] = tps(final.get("eval_count"), final.get("eval_duration"))
        extra.update(
            {
                "done_reason": final.get("done_reason"),
                "load_ms": ns_to_ms(final.get("load_duration")),
                "prompt_eval_ms": ns_to_ms(final.get("prompt_eval_duration")),
                "prompt_cached_tokens": final.get("prompt_eval_cached_count"),
                "eval_ms": ns_to_ms(final.get("eval_duration")),
                "server_total_ms": ns_to_ms(final.get("total_duration")),
                "prefill_tps": tps(final.get("prompt_eval_count"), final.get("prompt_eval_duration")),
            }
        )
    elif res["error"] is None:
        res["error"] = "stream ended without a done chunk"
    res["ollama"] = extra
    return res


def warmup(c: httpx.Client, model: str, payload: dict[str, Any], make_cold: bool) -> dict[str, Any]:
    """One untimed request before the timed loop. If make_cold, unload the model first so the
    recorded load_duration is a real cold load (weights may still sit in the OS file cache)."""
    before = loaded_names(c)
    unload_info = unload(c, model) if make_cold else None
    was_loaded = model in before and not (unload_info and unload_info["unloaded"])
    r = stream_chat(c, payload)
    return {
        "was_loaded_before": model in before,
        "unloaded_first": unload_info,
        "cold": not was_loaded,
        "load_ms": r["ollama"].get("load_ms"),
        "wall_ms": r["total_ms"],
        "prompt_tokens": r["prompt_tokens"],
        "prompt_cached_tokens": r["ollama"].get("prompt_cached_tokens"),
        "output_tokens": r["output_tokens"],
        "reply_preview": r["content"][:120],
        "tool_calls": [tc["name"] for tc in r["tool_calls"]],
        "error": r["error"],
        "ps_after": ps(c),
        "note": "cold = model not resident in Ollama before the request; weights may still be "
        "in the macOS file cache, so this is not a disk-cold load.",
    }


def base_meta(c: httpx.Client, harness: str, model: str) -> dict[str, Any]:
    return {
        "harness": harness,
        "model": model,
        "model_info": model_info(c, model),
        "ollama_version": ollama_version(c),
        "ollama_url": OLLAMA_URL,
        "timestamp": now_iso(),
        "power": power_source(),
        "python": sys.version.split()[0],
        "httpx": httpx.__version__,
    }


def write_json(path: str | Path, obj: Any) -> None:
    p = Path(path)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(obj, indent=2, ensure_ascii=False) + "\n")
