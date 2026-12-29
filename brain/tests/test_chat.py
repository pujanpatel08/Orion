import asyncio
import json
from datetime import UTC, datetime, timedelta

import httpx
import pytest

from fakes import FakeOllama, Recorder, make_client
from orion_brain.chat import (
    EMPTY_MESSAGE,
    FALLBACK_REPLY,
    MODEL_DOWN_MESSAGE,
    TOO_LONG_MESSAGE,
    ChatService,
)
from orion_brain.db import connect
from orion_brain.gate import ModelGate
from orion_brain.ollama import OllamaClient
from orion_brain.prompt import CORRECTIVE_NOTE, PrefixHolder
from orion_brain.rpc import INVALID_PARAMS, RpcError
from orion_brain.sessions import SessionStore

pytestmark = pytest.mark.anyio

NOW = datetime(2026, 12, 16, 19, 30, tzinfo=UTC)


@pytest.fixture
def svc(tmp_path):
    def make(fake, **kw):
        conn = connect(tmp_path / "o.sqlite")
        rec = Recorder()
        s = ChatService(
            client=make_client(fake),
            sessions=SessionStore(conn, now=lambda: NOW),
            prefix=PrefixHolder("## Preferences\n- Takes coffee black."),
            gate=ModelGate(),
            notify=rec,
            tz="America/New_York",
            now=lambda: NOW,
            **kw,
        )
        return s, rec, conn

    return make


async def run(service, text, session_id=None):
    params = {"text": text, **({"session_id": session_id} if session_id is not None else {})}
    d = await service.send(params)
    d.after()
    await service.wait_idle()
    return d.result["request_id"]


async def test_clock_question_skips_the_model(svc):
    s, rec, conn = svc(fake := FakeOllama())
    rid = await run(s, "what time is it in tokyo rn")
    assert rec.calls == [("chat.delta", {"request_id": rid, "text": "Thursday, December 17, 4:30 AM in Tokyo (tomorrow for you).", "cloud_ok": True}),
                         ("chat.done", {"request_id": rid, "dropped_sentences": 0})]
    assert fake.chat_bodies() == []
    assert [r[0] for r in conn.execute("select source from messages order by id")] == [None, "clock"]


async def test_streams_clean_sentences_and_reports_drops(svc):
    s, rec, _ = svc(FakeOllama(replies=[["Hang tight, I'll bring you a glass of water. ", "Drink it slowly. ", "Then sleep."]]))
    rid = await run(s, "im thirsty")
    assert [p["text"] for m, p in rec.calls if m == "chat.delta"] == ["Drink it slowly.", " Then sleep."]
    assert rec.calls[-1] == ("chat.done", {"request_id": rid, "dropped_sentences": 1})


async def test_regenerates_once_when_everything_is_dropped(svc):
    fake = FakeOllama(replies=[["I'm grabbing you some dumplings."], ["Frozen ones take four minutes."]])
    s, rec, _ = svc(fake)
    await run(s, "im hungry")
    assert [p["text"] for m, p in rec.calls if m == "chat.delta"] == ["Frozen ones take four minutes."]
    assert fake.chat_bodies()[1]["messages"][-1]["content"].endswith(CORRECTIVE_NOTE)


async def test_falls_back_after_failed_regeneration(svc):
    s, rec, _ = svc(FakeOllama(replies=[["I'm grabbing you some dumplings."]]))
    await run(s, "im hungry")
    assert [p["text"] for m, p in rec.calls if m == "chat.delta"] == [FALLBACK_REPLY]


async def test_model_down_sends_chat_error(svc):
    s, rec, _ = svc(FakeOllama(down=True))
    rid = await run(s, "is 91 prime")
    assert rec.calls == [("chat.error", {"request_id": rid, "message": MODEL_DOWN_MESSAGE})]


async def test_first_token_timeout(svc):
    s, rec, _ = svc(FakeOllama(replies=[["late."]], delay_s=1.0), first_token_timeout=0.1)
    rid = await run(s, "is 91 prime")
    assert rec.calls == [("chat.error", {"request_id": rid, "message": MODEL_DOWN_MESSAGE})]


@pytest.mark.parametrize("text,msg", [("x" * 20_001, TOO_LONG_MESSAGE), ("   ", EMPTY_MESSAGE)])
async def test_too_long_input_is_refused(svc, text, msg):
    s, rec, _ = svc(FakeOllama())
    with pytest.raises(RpcError) as e:
        await s.send({"text": text})
    assert (e.value.code, e.value.message) == (INVALID_PARAMS, msg) and rec.calls == []


async def test_new_send_cancels_the_running_one(svc):
    s, rec, conn = svc(FakeOllama(replies=[["One. ", "Two."]], delay_s=0.3))
    a = await s.send({"text": "first"}); a.after()
    b = await s.send({"text": "second"}); b.after(); await s.wait_idle()
    ids = {p["request_id"] for _, p in rec.calls}
    assert ids == {b.result["request_id"]}


async def test_cancel(svc):
    s, _, _ = svc(FakeOllama(replies=[["One."]], delay_s=0.3))
    d = await s.send({"text": "x"}); d.after()
    assert await s.cancel({"request_id": d.result["request_id"]}) == {"ok": True}
    assert await s.cancel({"request_id": "nope"}) == {"ok": False}


async def test_request_layout_and_options(svc):
    fake = FakeOllama(replies=[["Hey."]])
    s, _, _ = svc(fake)
    await run(s, "hi"); await run(s, "again")
    body = fake.chat_bodies()[-1]
    assert "- Takes coffee black." in body["messages"][0]["content"]
    assert [m["content"] for m in body["messages"][1:4]] == ["hi", "Hey.", "again"]
    assert body["messages"][-1]["content"].startswith("Current time: Wednesday, December 16, 2026, 2:30 PM")
    assert body["options"]["temperature"] == 0.7 and body["options"]["num_predict"] == 400


async def test_grounded_memory_claim_passes(svc):
    s, rec, _ = svc(FakeOllama(replies=[["Last time you said you take it black."]]))
    await run(s, "how do i take my coffee")
    assert [p["text"] for m, p in rec.calls if m == "chat.delta"] == ["Last time you said you take it black."]


class _StallAfterFirst(httpx.AsyncByteStream):
    """One streamed chunk with two sentences, then the model hangs."""

    def __init__(self, closed: list[bool]) -> None:
        self._closed = closed

    async def __aiter__(self):
        yield (json.dumps({"message": {"content": "One. Two. "}, "done": False}) + "\n").encode()
        await asyncio.sleep(60)

    async def aclose(self) -> None:
        self._closed.append(True)


async def test_cancel_mid_reply_keeps_partial_text_and_goes_quiet(tmp_path):
    closed: list[bool] = []

    async def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(200, stream=_StallAfterFirst(closed))

    conn = connect(tmp_path / "o.sqlite")
    rec = Recorder()
    s = ChatService(client=OllamaClient("http://127.0.0.1:50000", "m", transport=httpx.MockTransport(handler)),
                    sessions=SessionStore(conn, now=lambda: NOW), prefix=PrefixHolder(""), gate=ModelGate(),
                    notify=rec, tz="America/New_York", now=lambda: NOW)
    d = await s.send({"text": "count for me"}); d.after()
    for _ in range(100):
        if len(rec.calls) == 2: break
        await asyncio.sleep(0.01)
    assert await s.cancel({"request_id": d.result["request_id"]}) == {"ok": True}
    assert closed == [True]                         # the Ollama stream is closed, not left generating
    assert [m for m, _ in rec.calls] == ["chat.delta", "chat.delta"]
    rows = [tuple(r) for r in conn.execute("select role, content, source from messages order by id")]
    assert rows == [("user", "count for me", None), ("assistant", "One. Two.", "llm")]


async def test_unexpected_failure_still_ends_the_turn(svc, monkeypatch):
    s, rec, _ = svc(FakeOllama())

    def boom(*a, **kw):
        raise RuntimeError("bug")

    monkeypatch.setattr(s._client, "stream_chat", boom)
    rid = await run(s, "is 91 prime")
    assert rec.calls == [("chat.error", {"request_id": rid, "message": MODEL_DOWN_MESSAGE})]


async def test_send_continues_the_given_session(svc):
    service, rec, conn = svc(fake := FakeOllama(replies=[["March is mild."]]))
    store = service._sessions
    old = store.current(); store.add(old, "user", "plan Lisbon"); store.add(old, "assistant", "Sure.")
    other = store.new()
    ticks = iter(range(1, 100))
    store._now = lambda: NOW + timedelta(seconds=next(ticks))  # a later touch must beat the newer session
    await run(service, "what about weather", session_id=old)
    rows = conn.execute("select session_id, role from messages order by id").fetchall()
    assert [(r[0], r[1]) for r in rows[-2:]] == [(old, "user"), (old, "assistant")]
    assert store.current() == old and other != old
    sent = [m["content"] for m in fake.chat_bodies()[-1]["messages"]]
    assert "plan Lisbon" in sent and "Sure." in sent  # the model saw that conversation's history


async def test_send_to_unknown_session_is_rejected(svc):
    service, rec, conn = svc(FakeOllama(replies=[["x"]]))
    with pytest.raises(RpcError) as e:
        await service.send({"text": "hi", "session_id": "gone"})
    assert e.value.code == INVALID_PARAMS and "That conversation is gone." in str(e.value.args)


async def test_tools_body_is_stable(svc):
    from orion_brain.tools.registry import ollama_tools

    s, rec, conn = svc(fake := FakeOllama(replies=[["One."], ["Two."]]), tools=ollama_tools())
    await run(s, "hello there")
    await run(s, "and again")
    a, b = fake.chat_bodies()[:2]
    assert json.dumps(a["tools"]) == json.dumps(b["tools"]) and a["tools"]
    assert json.dumps(a["messages"][0]) == json.dumps(b["messages"][0])
    assert a["options"]["num_ctx"] == b["options"]["num_ctx"] == 32768
