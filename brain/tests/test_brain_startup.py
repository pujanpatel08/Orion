import asyncio
import json
import logging

import pytest
from fakes import FakeOllama

from orion_brain.brain import Brain
from orion_brain.handshake import Handshake
from orion_brain.memory.facts import NewFact


def make_brain(tmp_path, fake):
    (tmp_path / "d").mkdir(exist_ok=True)
    (tmp_path / "l").mkdir(exist_ok=True)
    hs = Handshake(v=1, token="ab" * 32, ollama_url="http://127.0.0.1:50000", data_dir=tmp_path / "d",
                   log_dir=tmp_path / "l", tz="America/New_York", model="qwen3.5:9b-nvfp4")
    return Brain(hs, transport=fake.transport())


@pytest.mark.anyio
async def test_startup_warms_with_prefix(tmp_path):
    fake = FakeOllama(ps_seq=[[], [{"name": "qwen3.5:9b-nvfp4", "size": 7134717396}]])
    brain = make_brain(tmp_path, fake)
    await brain.startup()
    for _ in range(100):
        if fake.chat_bodies():
            break
        await asyncio.sleep(0.02)
    warm = fake.chat_bodies()[0]
    assert warm["options"]["num_predict"] == 1 and warm["options"]["num_ctx"] == 32768 and warm["keep_alive"] == -1
    # warm() appends a short user message after the static prefix; the prefix must come first.
    assert warm["messages"][0] == {"role": "system", "content": brain.prefix.text}
    await brain.shutdown()


@pytest.mark.anyio
async def test_resolve_rebuilds_prefix_and_validates(tmp_path):
    fake = FakeOllama(ps_seq=[[{"name": "qwen3.5:9b-nvfp4", "size": 7134717396}]])
    brain = make_brain(tmp_path, fake)
    await brain.startup()
    h = brain.dispatcher
    resp, _ = await h.handle('{"jsonrpc":"2.0","id":1,"method":"memory.pending.list"}')
    assert '"facts": []' in resp
    resp, _ = await h.handle('{"jsonrpc":"2.0","id":2,"method":"memory.pending.resolve","params":{"decisions":[{"id":"nope","action":"keep"}]}}')
    assert '"code": -32602' in resp
    resp, _ = await h.handle('{"jsonrpc":"2.0","id":3,"method":"memory.pending.resolve","params":{"decisions":[{"id":"x","action":"bogus"}]}}')
    assert '"code": -32602' in resp
    resp, _ = await h.handle('{"jsonrpc":"2.0","id":4,"method":"status.get"}')
    assert '"brain_version": "0.1.0"' in resp
    await brain.shutdown()


@pytest.mark.anyio
async def test_a_remembered_fact_reaches_the_prefix_when_the_card_is_full(tmp_path, caplog):
    brain = make_brain(tmp_path, FakeOllama())
    brain.facts.add_pending([NewFact("interest", f"Interest number {i:03d} " + "x" * 40, "made up", 0.9, False, "import:claude_export",
                                     None, None, None, None, None, None, None, True) for i in range(60)])
    brain.facts.resolve([{"id": f["id"], "action": "keep"} for f in brain.facts.pending()])
    brain.refresh_prefix(warm=False)
    assert "Interest number" in brain.prefix.text
    with caplog.at_level(logging.INFO):
        assert brain._remember("Parks on level 3") is True
    assert "- Parks on level 3" in brain.prefix.text
    shown = brain.prefix.text.count("Interest number") + 1
    line = next(r.getMessage() for r in caplog.records if "profile card rebuilt" in r.getMessage())
    assert f"61 facts, {61 - shown} left out" in line and "Parks" not in caplog.text and "Interest" not in caplog.text
    assert len(brain.facts.active()) == 61
    await brain.shutdown()


@pytest.mark.anyio
async def test_shutdown_cancels_running_chat(tmp_path):
    fake = FakeOllama(delay_s=30)
    brain = make_brain(tmp_path, fake)
    brain.watchdog.set_loading()
    resp, after = await brain.dispatcher.handle('{"jsonrpc":"2.0","id":1,"method":"chat.send","params":{"text":"hello there"}}')
    after()
    await asyncio.sleep(0.1)
    await asyncio.wait_for(brain.shutdown(), 5)


@pytest.mark.anyio
async def test_exits_on_parent_exit_while_ollama_hangs(tmp_path, monkeypatch, capsys):
    import httpx

    from orion_brain import __main__ as entry

    async def hang(request):
        await asyncio.Event().wait()

    async def parent_gone(ppid):
        await asyncio.sleep(0.2)

    monkeypatch.setattr(entry, "wait_for_parent_exit", parent_gone)
    (tmp_path / "d").mkdir()
    (tmp_path / "l").mkdir()
    hs = Handshake(v=1, token="ab" * 32, ollama_url="http://127.0.0.1:50000", data_dir=tmp_path / "d",
                   log_dir=tmp_path / "l", tz="America/New_York", model="qwen3.5:9b-nvfp4")
    brain = Brain(hs, transport=httpx.MockTransport(hang))
    await asyncio.wait_for(entry._run(brain, 0), 5)  # the first /api/ps never answers
    assert '"port":' in capsys.readouterr().out


@pytest.mark.anyio
async def test_session_rpcs_round_trip(tmp_path):
    brain = make_brain(tmp_path, FakeOllama(down=True))

    async def rpc(i, method, params=None):
        msg = {"jsonrpc": "2.0", "id": i, "method": method, **({"params": params} if params is not None else {})}
        r, _ = await brain.dispatcher.handle(json.dumps(msg))
        return json.loads(r)

    sid = (await rpc(1, "chat.session.new"))["result"]["id"]
    brain.sessions.add(sid, "user", "is 91 prime")
    top = (await rpc(2, "chat.sessions.list", {"limit": 5}))["result"]["sessions"][0]
    assert top["id"] == sid and top["title"] == "is 91 prime" and set(top) == {"id", "started_at", "last_activity_at", "title"}
    got = (await rpc(3, "chat.session.get", {"id": sid}))["result"]
    assert got["id"] == sid and got["messages"][0]["content"] == "is 91 prime"
    gone = await rpc(4, "chat.session.get", {"id": "nope"})
    assert gone["error"] == {"code": -32602, "message": "That conversation is gone."}
    assert (await rpc(5, "chat.sessions.list", {"limit": 0}))["error"]["code"] == -32602
    await brain.shutdown()
