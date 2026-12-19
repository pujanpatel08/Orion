import asyncio

import pytest

from orion_brain.gate import ModelGate


@pytest.mark.anyio
async def test_background_waits_for_chat():
    gate, order = ModelGate(), []

    async def work():
        order.append("bg")
        return 1

    async with gate.chat():
        t = asyncio.create_task(gate.run_background(work))
        await asyncio.sleep(0.05)
        assert order == [] and gate.chat_active
    assert await t == 1


@pytest.mark.anyio
async def test_chat_preempts_and_background_retries():
    gate, calls = ModelGate(), [0]

    async def slow():
        calls[0] += 1
        await asyncio.sleep(0.3 if calls[0] == 1 else 0)
        return calls[0]

    t = asyncio.create_task(gate.run_background(slow))
    await asyncio.sleep(0.05)
    async with gate.chat():
        pass
    assert await t == 2


@pytest.mark.anyio
async def test_idle_seconds():
    now = [100.0]
    gate = ModelGate(monotonic=lambda: now[0])
    assert gate.idle_seconds() == float("inf")
    async with gate.chat():
        pass
    now[0] = 107.5
    assert gate.idle_seconds() == 7.5


@pytest.mark.anyio
async def test_background_does_not_start_inside_a_back_to_back_chat():
    gate, seen = ModelGate(), []

    async def work():
        seen.append(gate.chat_active)
        return 1

    first = gate.chat()
    await first.__aenter__()
    t = asyncio.create_task(gate.run_background(work))
    await asyncio.sleep(0)
    await first.__aexit__(None, None, None)
    async with gate.chat():  # starts before the background task gets to run
        await asyncio.sleep(0.05)
        assert seen == []
    assert await t == 1 and seen == [False]
