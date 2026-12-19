import pytest

from fakes import FakeOllama, Recorder, make_client
from orion_brain.gate import ModelGate
from orion_brain.prompt import PrefixHolder
from orion_brain.watchdog import Watchdog

pytestmark = pytest.mark.anyio

QWEN = "qwen3.5:9b-nvfp4"


def ps(size):
    return [{"name": QWEN, "size": size}]


async def test_ready_and_notifies_on_change_only():
    rec = Recorder()
    w = Watchdog(client=make_client(FakeOllama(ps_seq=[ps(7134717396)])), notify=rec, gate=ModelGate(), prefix=PrefixHolder())
    assert await w.poll_once() == {"ollama": "ready", "resident_gb": 7.13}
    await w.poll_once()
    assert rec.calls == [("status.changed", {"ollama": "ready", "resident_gb": 7.13})]
    assert w.status() == {"ollama": "ready", "resident_gb": 7.13, "brain_version": "0.1.0"}


async def test_loading_and_down():
    assert (await Watchdog(client=make_client(FakeOllama(ps_seq=[[]])), notify=Recorder(), gate=ModelGate(), prefix=PrefixHolder()).poll_once())["ollama"] == "loading"
    assert (await Watchdog(client=make_client(FakeOllama(down=True)), notify=Recorder(), gate=ModelGate(), prefix=PrefixHolder()).poll_once()) == {"ollama": "down", "resident_gb": 0.0}


async def test_reloads_after_three_high_polls_when_idle():
    fake = FakeOllama(ps_seq=[ps(10_500_000_000)])
    w = Watchdog(client=make_client(fake), notify=Recorder(), gate=ModelGate(), prefix=PrefixHolder("## Preferences\n- x"))
    for _ in range(3):
        await w.poll_once()
    bodies = fake.chat_bodies()
    assert bodies[0]["keep_alive"] == 0 and bodies[1]["options"]["num_predict"] == 1


async def test_no_reload_when_recently_chatting():
    clock = [1000.0]
    gate = ModelGate(monotonic=lambda: clock[0])
    async with gate.chat():
        pass
    clock[0] += 30
    fake = FakeOllama(ps_seq=[ps(10_500_000_000)])
    w = Watchdog(client=make_client(fake), notify=Recorder(), gate=gate, prefix=PrefixHolder())
    for _ in range(3):
        await w.poll_once()
    assert fake.chat_bodies() == []


async def test_rewarms_after_server_comes_back():
    fake = FakeOllama(ps_seq=[None, [], ps(7134717396)])
    prefix = PrefixHolder("## Preferences\n- x")
    w = Watchdog(client=make_client(fake), notify=Recorder(), gate=ModelGate(), prefix=prefix)
    for _ in range(4):
        await w.poll_once()
    warms = [b for b in fake.chat_bodies() if b["options"].get("num_predict") == 1]
    # NOTE (Task 2 review): warm() appends a user "hi"; the first message is the static system prompt.
    assert len(warms) == 1 and warms[0]["messages"][0] == {"role": "system", "content": prefix.text}
