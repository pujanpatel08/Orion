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
