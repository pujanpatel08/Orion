"""Authenticated loopback WebSocket server (only /rpc)."""
from __future__ import annotations

import hashlib
import hmac

from fastapi import FastAPI, WebSocket
from starlette.websockets import WebSocketDisconnect

from .hub import Hub
from .rpc import Dispatcher, notification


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
        await hub.attach(ws)
        try:
            await hub.send_text(notification("session.hello", {"proof": hello_proof(token)}))
            while True:
                text = await ws.receive_text()
                response, after = await dispatcher.handle(text)
                if response is not None:
                    await hub.send_text(response)
                if after is not None:
                    after()
        except WebSocketDisconnect:
            pass
        finally:
            hub.detach(ws)

    return app
