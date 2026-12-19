"""Authenticated loopback WebSocket server (only /rpc)."""
from __future__ import annotations

import hashlib
import hmac
import json

from fastapi import FastAPI, WebSocket
from starlette.websockets import WebSocketDisconnect, WebSocketState

from .hub import Hub
from .rpc import PARSE_ERROR, Dispatcher, notification

_BINARY_FRAME = json.dumps({"jsonrpc": "2.0", "id": None, "error": {"code": PARSE_ERROR, "message": "Parse error"}})


def hello_proof(token: str) -> str:
    return hmac.new(token.encode("utf-8"), b"orion-brain-hello", hashlib.sha256).hexdigest()


def create_app(*, token: str, dispatcher: Dispatcher, hub: Hub) -> FastAPI:
    app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)

    @app.websocket("/rpc")
    async def rpc(ws: WebSocket) -> None:
        if "origin" in ws.headers or not hmac.compare_digest(
            ws.headers.get("x-orion-token", "").encode(), token.encode()
        ):
            await ws.close(code=1008)
            return
        await ws.accept()
        try:
            # Hello goes out before the socket is visible to the hub, so no notification can precede it.
            await ws.send_text(notification("session.hello", {"proof": hello_proof(token)}))
            await hub.attach(ws)
            while ws.application_state == WebSocketState.CONNECTED:
                message = await ws.receive()
                if message["type"] == "websocket.disconnect":
                    break
                text = message.get("text")
                if text is None:
                    await hub.send_text(_BINARY_FRAME, to=ws)
                    continue
                response, after = await dispatcher.handle(text)
                if response is not None:
                    await hub.send_text(response, to=ws)
                if after is not None:
                    after()
        except WebSocketDisconnect:
            pass
        finally:
            hub.detach(ws)

    return app
