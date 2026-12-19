import json
import queue
import secrets
import subprocess
import sys
import threading
from subprocess import PIPE

import pytest
from websockets.exceptions import InvalidStatus
from websockets.sync.client import connect

from orion_brain.server import hello_proof


def readline_with_timeout(stream, seconds):
    q: queue.Queue = queue.Queue()
    threading.Thread(target=lambda: q.put(stream.readline()), daemon=True).start()
    return q.get(timeout=seconds)


def test_brain_process_end_to_end(tmp_path):
    token = secrets.token_hex(32)
    p = subprocess.Popen([sys.executable, "-I", "-m", "orion_brain"], stdin=PIPE, stdout=PIPE, stderr=PIPE, cwd=tmp_path)
    hs = {"v": 1, "token": token, "ollama_url": "http://127.0.0.1:9", "data_dir": str(tmp_path / "data"),
          "log_dir": str(tmp_path / "logs"), "tz": "America/New_York", "model": "qwen3.5:9b-nvfp4"}
    p.stdin.write((json.dumps(hs) + "\n").encode())
    p.stdin.flush()
    ready = json.loads(readline_with_timeout(p.stdout, 15))
    assert ready["v"] == 1 and ready["pid"] == p.pid
    url = f"ws://127.0.0.1:{ready['port']}/rpc"
    with pytest.raises(InvalidStatus):
        connect(url, additional_headers={"X-Orion-Token": "0" * 64})
    with pytest.raises(InvalidStatus):
        connect(url, additional_headers={"X-Orion-Token": token}, origin="http://evil.example")
    with connect(url, additional_headers={"X-Orion-Token": token}) as ws:
        assert json.loads(ws.recv(timeout=5))["params"]["proof"] == hello_proof(token)
        ws.send(json.dumps({"jsonrpc": "2.0", "id": 1, "method": "chat.send", "params": {"text": "what time is it in tokyo"}}))
        rid = json.loads(ws.recv(timeout=5))["result"]["request_id"]
        delta = json.loads(ws.recv(timeout=5))
        assert delta["method"] == "chat.delta" and " in Tokyo" in delta["params"]["text"]
        assert json.loads(ws.recv(timeout=5)) == {"jsonrpc": "2.0", "method": "chat.done", "params": {"request_id": rid, "dropped_sentences": 0}}
        ws.send(json.dumps({"jsonrpc": "2.0", "id": 2, "method": "status.get"}))
        assert json.loads(ws.recv(timeout=5))["result"] == {"ollama": "down", "resident_gb": 0.0, "brain_version": "0.1.0"}
    p.stdin.close()
    assert p.wait(timeout=5) == 0
    assert (tmp_path / "data" / "orion.sqlite").exists()
    assert b"tokyo" not in p.stderr.read().lower()  # no chat text in logs
