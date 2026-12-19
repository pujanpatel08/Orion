import orion_brain
from fastapi import FastAPI, WebSocket
from fastapi.testclient import TestClient

def test_version():
    assert orion_brain.__version__ == "0.1.0"

def test_websocket_roundtrip_on_python_314():
    app = FastAPI()
    @app.websocket("/ws")
    async def ws(sock: WebSocket):
        await sock.accept()
        await sock.send_text(await sock.receive_text())
    with TestClient(app).websocket_connect("/ws") as c:
        c.send_text("hi")
        assert c.receive_text() == "hi"
