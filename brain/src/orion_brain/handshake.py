"""The one-line stdin handshake from the app, and the stdout ready line."""
from __future__ import annotations

import json
import os
import re
from dataclasses import dataclass
from pathlib import Path
from zoneinfo import available_timezones

_KEYS = {"v", "token", "ollama_url", "data_dir", "log_dir", "tz", "model"}
_TOKEN = re.compile(r"^[0-9a-f]{64}$")
_URL = re.compile(r"^http://127\.0\.0\.1:(\d{1,5})$")
SHARED_PORT = 11434


class HandshakeError(ValueError):
    """Raised with the offending field name only (never its value)."""


@dataclass(frozen=True)
class Handshake:
    v: int
    token: str
    ollama_url: str
    data_dir: Path
    log_dir: Path
    tz: str
    model: str


def _dir(value: object, field: str) -> Path:
    if not isinstance(value, str) or not value or not os.path.isabs(value):
        raise HandshakeError(field)
    path = Path(value)
    try:
        path.mkdir(mode=0o700, parents=True, exist_ok=True)
    except OSError as e:
        raise HandshakeError(field) from e
    return path


def parse_handshake(line: str) -> Handshake:
    try:
        raw = json.loads(line)
    except (ValueError, TypeError) as e:
        raise HandshakeError("json") from e
    if not isinstance(raw, dict):
        raise HandshakeError("json")
    if set(raw) != _KEYS:
        raise HandshakeError("keys")
    if raw["v"] != 1 or isinstance(raw["v"], bool):
        raise HandshakeError("v")
    token = raw["token"]
    if not isinstance(token, str) or not _TOKEN.match(token):
        raise HandshakeError("token")
    url = raw["ollama_url"]
    m = _URL.match(url) if isinstance(url, str) else None
    if m is None or not 0 < int(m.group(1)) < 65536 or int(m.group(1)) == SHARED_PORT:
        raise HandshakeError("ollama_url")
    tz = raw["tz"]
    if not isinstance(tz, str) or tz not in available_timezones():
        raise HandshakeError("tz")
    model = raw["model"]
    if not isinstance(model, str) or not model:
        raise HandshakeError("model")
    return Handshake(v=1, token=token, ollama_url=url, data_dir=_dir(raw["data_dir"], "data_dir"),
                     log_dir=_dir(raw["log_dir"], "log_dir"), tz=tz, model=model)


def ready_line(port: int, pid: int) -> str:
    return json.dumps({"v": 1, "port": port, "pid": pid}, separators=(",", ":"))
