import json

import pytest

from orion_brain.rpc import Dispatcher


@pytest.mark.anyio
async def test_dispatch_errors():
    async def boom(p):
        raise RuntimeError("secret detail")

    d = Dispatcher({"boom": boom})
    assert json.loads((await d.handle("{bad"))[0])["error"]["code"] == -32700
    assert json.loads((await d.handle('{"jsonrpc":"2.0","id":1,"method":"nope"}'))[0]) == {
        "jsonrpc": "2.0", "id": 1, "error": {"code": -32601, "message": "Method not found"}}
    assert json.loads((await d.handle('{"jsonrpc":"2.0","id":2,"method":"boom","params":[1]}'))[0])["error"]["code"] == -32602
    r = json.loads((await d.handle('{"jsonrpc":"2.0","id":3,"method":"boom"}'))[0])
    assert r["error"] == {"code": -32603, "message": "Internal error"}
    assert (await d.handle('{"jsonrpc":"2.0","method":"boom"}'))[0] is None
