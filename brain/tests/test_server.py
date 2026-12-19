import asyncio

import pytest
from starlette.testclient import TestClient
from starlette.websockets import WebSocketDisconnect

from orion_brain.hub import Hub
from orion_brain.rpc import Deferred, Dispatcher
from orion_brain.server import create_app, hello_proof

TOKEN = "0123456789abcdef" * 4
HDR = {"X-Orion-Token": TOKEN}


def make(handlers):
    hub = Hub()
    return TestClient(create_app(token=TOKEN, dispatcher=Dispatcher(handlers), hub=hub)), hub


def test_hello_proof_vector():
    assert hello_proof(TOKEN) == "3757bbd3cd6e84dc93d4e57c888e4b582e0d6062a2988eabacc8c9b382f30999"


def test_first_message_is_hello():
    c, _ = make({})
    with c.websocket_connect("/rpc", headers=HDR) as ws:
        assert ws.receive_json() == {"jsonrpc": "2.0", "method": "session.hello", "params": {"proof": hello_proof(TOKEN)}}


@pytest.mark.parametrize("headers", [{}, {"X-Orion-Token": "f" * 64}, {**HDR, "Origin": "http://evil.example"}])
def test_rejected_connections(headers):
    c, _ = make({})
    with pytest.raises(WebSocketDisconnect):
        with c.websocket_connect("/rpc", headers=headers) as ws:
            ws.receive_json()


def test_no_http_routes():
    c, _ = make({})
    assert c.get("/docs").status_code == 404 and c.get("/openapi.json").status_code == 404


def test_response_precedes_deferred_notifications():
    hub_box = {}

    async def send(p):
        return Deferred({"request_id": "r1"}, after=lambda: asyncio.get_running_loop().create_task(
            hub_box["hub"].notify("chat.delta", {"request_id": "r1", "text": "x"})))

    c, hub = make({"chat.send": send})
    hub_box["hub"] = hub
    with c.websocket_connect("/rpc", headers=HDR) as ws:
        ws.receive_json()
        ws.send_json({"jsonrpc": "2.0", "id": 7, "method": "chat.send", "params": {}})
        assert ws.receive_json() == {"jsonrpc": "2.0", "id": 7, "result": {"request_id": "r1"}}
        assert ws.receive_json()["method"] == "chat.delta"


class FakeWS:
    def __init__(self, fail=False):
        self.sent, self.closed, self.fail = [], False, fail

    async def send_text(self, text):
        if self.fail:
            raise OSError("gone")
        self.sent.append(text)

    async def close(self, code=1000):
        self.closed = True


@pytest.mark.anyio
async def test_hub_replaces_and_targets():
    hub = Hub()
    await hub.notify("x", {})                      # nothing attached: silently dropped
    a, b = FakeWS(), FakeWS()
    await hub.attach(a)
    await hub.attach(b)
    assert a.closed and not b.closed
    await hub.send_text("stale", to=a)             # a response for the replaced connection is dropped
    await hub.notify("status.changed", {})
    assert a.sent == [] and len(b.sent) == 1
    hub.detach(a)                                  # detaching a replaced socket keeps the live one
    await hub.notify("y", {})
    assert len(b.sent) == 2
    await hub.attach(FakeWS(fail=True))
    await hub.notify("z", {})                      # a failing send is swallowed


def test_hello_precedes_racing_notification():
    class RacingHub(Hub):
        async def attach(self, ws):
            await super().attach(ws)
            await self.notify("status.changed", {"ollama": "down", "resident_gb": 0.0})

    hub = RacingHub()
    c = TestClient(create_app(token=TOKEN, dispatcher=Dispatcher({}), hub=hub))
    with c.websocket_connect("/rpc", headers=HDR) as ws:
        assert ws.receive_json()["method"] == "session.hello"
        assert ws.receive_json()["method"] == "status.changed"


def test_binary_frame_gets_parse_error():
    async def ping(p):
        return {"ok": True}

    c, _ = make({"ping": ping})
    with c.websocket_connect("/rpc", headers=HDR) as ws:
        ws.receive_json()
        ws.send_bytes(b"\x00\x01")
        assert ws.receive_json()["error"]["code"] == -32700
        ws.send_json({"jsonrpc": "2.0", "id": 1, "method": "ping"})
        assert ws.receive_json()["result"] == {"ok": True}


def test_response_for_replaced_connection_is_dropped():
    newer = FakeWS()
    box = {}

    async def slow(p):
        await box["hub"].attach(newer)             # a newer connection takes over mid-request
        return {"ok": True}

    c, hub = make({"slow": slow})
    box["hub"] = hub
    with c.websocket_connect("/rpc", headers=HDR) as ws:
        ws.receive_json()
        ws.send_json({"jsonrpc": "2.0", "id": 1, "method": "slow"})
        with pytest.raises(WebSocketDisconnect):
            ws.receive_json()
    assert newer.sent == []
