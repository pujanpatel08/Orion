import json

import pytest

from orion_brain.handshake import HandshakeError, parse_handshake, ready_line

GOOD = {"v": 1, "token": "ab" * 32, "ollama_url": "http://127.0.0.1:50123", "data_dir": "/tmp/o", "log_dir": "/tmp/l",
        "tz": "America/New_York", "model": "qwen3.5:9b-nvfp4"}


def test_parses_good_line(tmp_path):
    hs = parse_handshake(json.dumps({**GOOD, "data_dir": str(tmp_path / "d"), "log_dir": str(tmp_path / "l")}))
    assert hs.data_dir == tmp_path / "d" and hs.tz == "America/New_York"
    assert (tmp_path / "d").is_dir() and (tmp_path / "d").stat().st_mode & 0o777 == 0o700


@pytest.mark.parametrize("field,value", [("v", 2), ("token", "AB" * 32), ("token", "ab" * 31), ("ollama_url", "http://127.0.0.1:11434"),
    ("ollama_url", "http://192.168.1.2:50123"), ("ollama_url", "https://127.0.0.1:50123"), ("data_dir", "relative/path"),
    ("tz", "Mars/Olympus"), ("model", ""), ("extra", 1)])
def test_rejects_bad_field(field, value):
    with pytest.raises(HandshakeError):
        parse_handshake(json.dumps({**GOOD, field: value}))


def test_rejects_missing_key():
    with pytest.raises(HandshakeError):
        parse_handshake(json.dumps({k: v for k, v in GOOD.items() if k != "tz"}))


def test_rejects_non_json():
    with pytest.raises(HandshakeError):
        parse_handshake("nope")


def test_ready_line():
    assert ready_line(50123, 4242) == '{"v":1,"port":50123,"pid":4242}'
