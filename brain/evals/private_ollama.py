"""Start a private `ollama serve` on a random loopback port for live evals (never port 11434)."""

from __future__ import annotations

import contextlib
import os
import signal
import socket
import subprocess
import time
from collections.abc import Iterator
from pathlib import Path

import httpx

OLLAMA_BIN = "/Applications/Ollama.app/Contents/Resources/ollama"
# Override with ORION_EVAL_MODEL to try another model before switching the app to it.
MODEL = os.environ.get("ORION_EVAL_MODEL", "orion-abliterated-text:9b")


def ollama_env(home: str, port: int, kv_dir: str, policy: str = "lean") -> dict[str, str]:
    """Mirrors app/Orion/Ollama/OllamaEnv.swift (Task 21)."""
    return {
        "HOME": home,
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "OLLAMA_HOST": f"127.0.0.1:{port}",
        "OLLAMA_KV_CACHE_DIR": kv_dir,
        "OLLAMA_KV_CACHE_DISK_SIZE": "2GiB",
        "OLLAMA_KV_CACHE_DISK_TTL": "24h",
        "OLLAMA_KV_CACHE_POLICY": policy,
        "OLLAMA_KV_CACHE_TYPE": "q8_0",
        "LLAMA_ARG_CACHE_RAM": "512",
        "OLLAMA_NOPRUNE": "1",
        "OLLAMA_NO_CLOUD": "1",
        "OLLAMA_KEEP_ALIVE": "-1",
        "OLLAMA_CONTEXT_LENGTH": "32768",
        "OLLAMA_NUM_PARALLEL": "1",
        "OLLAMA_MAX_LOADED_MODELS": "2",
        "OLLAMA_MAX_QUEUE": "8",
    }


def _free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


@contextlib.contextmanager
def private_ollama(kv_dir: Path, log: Path, policy: str = "lean") -> Iterator[str]:
    kv_dir.mkdir(parents=True, exist_ok=True)
    log.parent.mkdir(parents=True, exist_ok=True)
    port = _free_port()
    env = ollama_env(os.path.expanduser("~"), port, str(kv_dir), policy)
    with log.open("ab") as lf:
        proc = subprocess.Popen([OLLAMA_BIN, "serve"], env=env, stdout=lf, stderr=lf, start_new_session=True)
    base = f"http://127.0.0.1:{port}"
    try:
        deadline = time.monotonic() + 10
        while True:
            if proc.poll() is not None:
                raise RuntimeError("private ollama exited during startup")
            try:
                if httpx.get(base + "/", timeout=1, trust_env=False).status_code == 200:
                    break
            except httpx.HTTPError:
                pass
            if time.monotonic() > deadline:
                raise RuntimeError("private ollama did not start within 10 s")
            time.sleep(0.05)
        tags = httpx.get(base + "/api/tags", timeout=5, trust_env=False).json()
        if not any(MODEL in (m.get("name"), m.get("model")) for m in tags.get("models", [])):
            raise RuntimeError(f"model {MODEL} is not available to the private server")
        yield base
    finally:
        with contextlib.suppress(ProcessLookupError):
            os.killpg(proc.pid, signal.SIGTERM)
        try:
            proc.wait(timeout=6)
        except subprocess.TimeoutExpired:
            pass
        # SIGKILL the whole group even when `serve` exited in time: a runner that ignored SIGTERM would hold ~7 GB.
        with contextlib.suppress(ProcessLookupError):
            os.killpg(proc.pid, signal.SIGKILL)
        proc.wait()
