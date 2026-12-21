import pytest

from fakes import MODEL, FakeOllama, make_client
from orion_brain.ollama import Delta, Done, OllamaClient, OllamaError, OllamaUnavailable, ToolCall, ToolCalls

pytestmark = pytest.mark.anyio

MSGS = [{"role": "user", "content": "x"}]


async def test_every_chat_request_pins_ctx_think_keep_alive():
    fake = FakeOllama(replies=[["Hi."]], json_replies=['{"facts": []}'])
    c = make_client(fake)
    [e async for e in c.stream_chat(MSGS)]
    await c.warm([{"role": "system", "content": "p"}])
    await c.chat_json(MSGS, {"type": "object"})
    bodies = fake.chat_bodies()
    assert len(bodies) == 3
    for b in bodies:
        assert b["model"] == MODEL and b["think"] is False and b["keep_alive"] == -1
        assert b["options"]["num_ctx"] == 32768


async def test_unload_is_the_only_keep_alive_zero():
    fake = FakeOllama()
    c = make_client(fake)
    await c.unload()
    assert fake.chat_bodies()[-1] == {"model": MODEL, "messages": [], "keep_alive": 0}


@pytest.mark.anyio
@pytest.mark.parametrize(
    "url",
    [
        "http://127.0.0.1:11434",
        "http://10.0.0.5:5000",
        "http://localhost:5000",
        "https://127.0.0.1:5000",
    ],
)
async def test_refuses_shared_or_non_loopback_server(url):
    with pytest.raises(ValueError):
        OllamaClient(url, MODEL)


async def test_stream_yields_deltas_then_done():
    c = make_client(FakeOllama(replies=[["Hel", "lo."]]))
    events = [e async for e in c.stream_chat(MSGS)]
    assert [e.text for e in events if isinstance(e, Delta)] == ["Hel", "lo."]
    assert isinstance(events[-1], Done) and events[-1].stats.output_tokens == 2


async def test_leaked_think_tags_are_hidden():
    c = make_client(FakeOllama(replies=[["<think>plan</think>", "Hi."]]))
    text = "".join(
        e.text for e in [e async for e in c.stream_chat(MSGS)] if isinstance(e, Delta)
    )
    assert text == "Hi."


async def test_down_server():
    c = make_client(FakeOllama(down=True))
    with pytest.raises(OllamaUnavailable):
        [e async for e in c.stream_chat(MSGS)]
    assert await c.version() is None


async def test_error_chunk_raises():
    with pytest.raises(OllamaError):
        [
            e
            async for e in make_client(
                FakeOllama(replies=[["x"]], error="boom")
            ).stream_chat(MSGS)
        ]


async def test_ps_tags_version():
    c = make_client(FakeOllama(ps_seq=[[{"name": MODEL, "size": 7134717396}]]))
    assert await c.resident_bytes() == 7134717396
    assert await c.has_model() is True
    assert await c.version() == "0.40.24"


async def test_ps_unreachable_raises_unavailable():
    with pytest.raises(OllamaUnavailable):
        await make_client(FakeOllama(down=True)).resident_bytes()
    c = make_client(FakeOllama(ps_seq=[None, []]))
    with pytest.raises(OllamaUnavailable):
        await c.resident_bytes()
    assert await c.resident_bytes() is None


async def test_mid_stream_transport_failure_is_ollama_error():
    import httpx

    async def handler(request):
        async def body():
            yield b'{"message": {"content": "Hi"}, "done": false}\n'
            raise httpx.ReadError("reset", request=request)

        return httpx.Response(200, content=body())

    c = OllamaClient("http://127.0.0.1:50000", MODEL, transport=httpx.MockTransport(handler))
    with pytest.raises(OllamaError):
        [e async for e in c.stream_chat(MSGS)]


TOOLS = [{"type": "function", "function": {"name": "set_volume", "description": "d", "parameters": {"type": "object"}}}]


async def test_stream_yields_tool_calls():
    fake = FakeOllama(tool_replies=[[ToolCall("set_volume", {"level": 30})]])
    events = [e async for e in make_client(fake).stream_chat(MSGS, tools=TOOLS)]
    assert events[0] == ToolCalls((ToolCall("set_volume", {"level": 30}),))
    assert isinstance(events[-1], Done)
    assert fake.chat_bodies()[0]["tools"] == TOOLS


def _raw_client(arguments):
    import httpx
    import json

    async def handler(request):
        msg = {"role": "assistant", "content": "", "tool_calls": [{"function": {"name": "set_volume", "arguments": arguments}}]}
        return httpx.Response(200, content=(json.dumps({"message": msg, "done": True}) + "\n").encode())

    return OllamaClient("http://127.0.0.1:50000", MODEL, transport=httpx.MockTransport(handler))


async def test_string_arguments_are_parsed():
    events = [e async for e in _raw_client('{"level": 30}').stream_chat(MSGS, tools=TOOLS)]
    assert events[0] == ToolCalls((ToolCall("set_volume", {"level": 30}),))


async def test_malformed_arguments_are_flagged():
    events = [e async for e in _raw_client("{level:").stream_chat(MSGS, tools=TOOLS)]
    assert events[0] == ToolCalls((ToolCall("set_volume", {"__invalid__": "{level:"}),))


async def test_warm_sends_tools():
    fake = FakeOllama()
    await make_client(fake).warm([{"role": "system", "content": "p"}], tools=TOOLS)
    assert fake.chat_bodies()[0]["tools"] == TOOLS


async def test_warm_does_not_use_up_a_tool_reply():
    fake = FakeOllama(tool_replies=[[ToolCall("set_volume", {"level": 30})]])
    client = make_client(fake)
    await client.warm([{"role": "system", "content": "p"}], tools=TOOLS)
    events = [e async for e in client.stream_chat(MSGS, tools=TOOLS)]
    assert events[0] == ToolCalls((ToolCall("set_volume", {"level": 30}),))
