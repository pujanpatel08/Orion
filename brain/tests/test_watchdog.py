import asyncio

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


async def test_rewarms_after_fast_restart_without_a_failed_poll():
    # OllamaSupervisor restarts on the same port in ~1.5 s, usually between two 10 s polls.
    fake = FakeOllama(ps_seq=[ps(7134717396), [], [], ps(7134717396)])
    prefix = PrefixHolder("## Preferences\n- x")
    w = Watchdog(client=make_client(fake), notify=Recorder(), gate=ModelGate(), prefix=prefix)
    for _ in range(4):
        await w.poll_once()
    warms = [b for b in fake.chat_bodies() if b["options"].get("num_predict") == 1]
    assert len(warms) == 1 and warms[0]["messages"][0] == {"role": "system", "content": prefix.text}


async def test_first_poll_does_not_warm():
    fake = FakeOllama(ps_seq=[[], []])
    w = Watchdog(client=make_client(fake), notify=Recorder(), gate=ModelGate(), prefix=PrefixHolder())
    for _ in range(2):
        await w.poll_once()
    assert fake.chat_bodies() == []


async def test_reload_is_dropped_when_a_chat_preempts_it():
    clock = [1000.0]
    gate = ModelGate(monotonic=lambda: clock[0])
    fake = FakeOllama(ps_seq=[ps(10_500_000_000)])
    w = Watchdog(client=make_client(fake), notify=Recorder(), gate=gate, prefix=PrefixHolder())
    started = asyncio.Event()
    unloads = []

    async def slow_unload():
        unloads.append(1)
        started.set()
        await asyncio.sleep(10)

    w._client.unload = slow_unload
    for _ in range(2):
        await w.poll_once()
    third = asyncio.create_task(w.poll_once())
    await started.wait()
    async with gate.chat():  # the owner types mid-reload; the gate cancels and later retries
        pass
    await asyncio.wait_for(third, 2)
    assert len(unloads) == 1 and fake.chat_bodies() == []


# --- giving the memory back while nobody uses Orion ---

def sleeper(ps_seq, **kw):
    clock = [1000.0]
    fake, rec, gate = FakeOllama(ps_seq=ps_seq, **kw), Recorder(), ModelGate(monotonic=lambda: clock[0])
    w = Watchdog(client=make_client(fake), notify=rec, gate=gate, prefix=PrefixHolder(), monotonic=lambda: clock[0])
    return w, fake, rec, gate, clock


async def test_unloads_after_ten_idle_minutes_and_stays_unloaded():
    w, fake, rec, gate, clock = sleeper([ps(6_000_000_000), ps(6_000_000_000), []])
    async with gate.chat():
        pass
    clock[0] += 599
    await w.poll_once()
    assert fake.chat_bodies() == []
    clock[0] += 1
    await w.poll_once()
    assert [b["keep_alive"] for b in fake.chat_bodies()] == [0]
    for _ in range(3):  # a model put away on purpose is not re-warmed, and not "loading"
        assert (await w.poll_once())["ollama"] == "asleep"
    assert len(fake.chat_bodies()) == 1 and rec.calls[-1] == ("status.changed", {"ollama": "asleep", "resident_gb": 0.0})


async def test_wake_loads_then_warms_once():
    w, fake, rec, gate, clock = sleeper([ps(6_000_000_000), []])
    clock[0] += 700
    await w.poll_once()
    await w.wake()
    await w.wake()  # the hotkey and the wake word can both ask
    await w._waking
    load, warm = fake.chat_bodies()[1:]
    assert load["messages"] == [] and load["keep_alive"] == -1 and load["options"]["num_ctx"] == warm["options"]["num_ctx"]
    assert warm["options"]["num_predict"] == 1 and not w.asleep
    assert rec.calls[-1][1]["ollama"] == "loading"


async def test_opening_orion_keeps_the_model_loaded():
    w, fake, _, _, clock = sleeper([ps(6_000_000_000)])
    clock[0] += 590
    await w.wake()
    clock[0] += 100
    await w.poll_once()
    assert fake.chat_bodies() == []


async def test_a_question_does_not_cancel_the_load():
    w, fake, _, gate, clock = sleeper([ps(6_000_000_000), []])
    clock[0] += 700
    await w.poll_once()
    fake.delay_s = 0.05
    await w.wake()
    await asyncio.sleep(0.01)
    async with gate.chat():
        await asyncio.sleep(0.1)
        assert [len(b["messages"]) for b in fake.chat_bodies()[1:]] == [0]
    await w._waking
    assert len(fake.chat_bodies()) == 3


async def test_never_unloads_during_a_reply_or_an_import():
    w, fake, _, gate, clock = sleeper([ps(6_000_000_000)])
    clock[0] += 700
    async with gate.chat():
        await w.poll_once()
    clock[0] += 700
    hold = asyncio.Event()
    job = asyncio.create_task(gate.run_background(hold.wait))
    await asyncio.sleep(0.01)
    await w.poll_once()
    assert fake.chat_bodies() == []
    hold.set()
    await job


async def test_a_reply_that_loaded_the_model_itself_ends_the_sleep():
    w, fake, _, gate, clock = sleeper([ps(6_000_000_000), [], ps(6_000_000_000)])
    clock[0] += 700
    await w.poll_once()
    await w.poll_once()
    async with gate.chat():
        pass
    assert (await w.poll_once())["ollama"] == "ready" and not w.asleep
