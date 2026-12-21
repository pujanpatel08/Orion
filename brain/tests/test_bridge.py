import asyncio

import pytest

from fakes import Recorder
from orion_brain.tools.bridge import ActionBridge
from orion_brain.tools.policy import Decision
from orion_brain.tools.registry import Tier

pytestmark = pytest.mark.anyio

AUTO = Decision(Tier.AUTO, "named")


async def _wait_for(rec, n):
    for _ in range(200):
        if len(rec.calls) >= n:
            return
        await asyncio.sleep(0.005)
    raise AssertionError("no notification")


async def test_run_sends_action_run_and_resolves_on_result():
    rec = Recorder()
    b = ActionBridge(rec)
    task = asyncio.create_task(b.run("r1", "set_volume", {"level": 30}, AUTO, "Set volume to 30"))
    await _wait_for(rec, 1)
    method, p = rec.calls[0]
    assert method == "action.run"
    assert (p["request_id"], p["tool"], p["args"], p["tier"], p["reason"], p["summary"], p["tainted"]) == (
        "r1", "set_volume", {"level": 30}, "auto", "named", "Set volume to 30", False)
    assert await b.result({"call_id": p["call_id"], "ok": True, "result": {"level": 30}, "undo_id": "u1"}) == {"ok": True}
    assert await task == {"ok": True, "result": {"level": 30}, "undo_id": "u1"}


async def test_unknown_call_id_is_not_ok():
    assert await ActionBridge(Recorder()).result({"call_id": "nope", "ok": True}) == {"ok": False}


async def test_timeout_gives_error_result():
    rec = Recorder()
    b = ActionBridge(rec, timeout_s=0.05)
    assert await b.run("r1", "media", {"action": "play"}, AUTO, "Play") == {"ok": False, "error": "timed out"}
    assert [m for m, _ in rec.calls] == ["action.run", "action.cancel"]


async def test_cancel_all_sends_cancel_and_resolves():
    rec = Recorder()
    b = ActionBridge(rec)
    task = asyncio.create_task(b.run("r1", "media", {"action": "play"}, AUTO, "Play"))
    await _wait_for(rec, 1)
    await b.cancel_all("r1")
    assert await task == {"ok": False, "error": "cancelled"}
    assert rec.calls[1] == ("action.cancel", {"call_id": rec.calls[0][1]["call_id"]})


async def test_cancel_all_leaves_other_requests_alone():
    rec = Recorder()
    b = ActionBridge(rec)
    task = asyncio.create_task(b.run("r1", "media", {"action": "play"}, AUTO, "Play"))
    await _wait_for(rec, 1)
    await b.cancel_all("other")
    assert not task.done()
    await b.cancel_all()
    assert (await task)["error"] == "cancelled"
