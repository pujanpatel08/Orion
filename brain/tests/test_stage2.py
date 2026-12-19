import json

import pytest

from fakes import FakeOllama, make_client
from orion_brain.importer.sources import SourceItem
from orion_brain.importer.stage2 import EXTRACT_SCHEMA, Chunk, chunk_prose, extract, wrap_chunk


def test_chunk_limits():
    items = [SourceItem("about.md", "\n".join(f"Sentence number {i} " + "x" * 80 for i in range(100)))]
    chunks = chunk_prose(items)
    assert all(len(c.text) <= 7000 and sum(1 for l in c.text.splitlines() if l.strip()) <= 40 for c in chunks)
    assert all(f"Sentence number {i} " in "".join(c.text for c in chunks) for i in range(100))


def test_long_line_cut_at_space():
    chunks = chunk_prose([SourceItem("a.md", "word " * 3000)])
    assert len(chunks) > 1 and all(len(c.text) <= 7000 for c in chunks)


def test_wrap():
    assert wrap_chunk(Chunk("a.md", 0, "hi"), "abc123") == "<<DOC abc123>>\nhi\n<<END abc123>>"


@pytest.mark.anyio
async def test_extract_sends_schema_and_retries_once():
    fact = {"category": "preference", "text": "Takes coffee black", "evidence": "I take my coffee black.",
            "confidence": 0.9, "sensitive": False, "valid_from": None}
    fake = FakeOllama(json_replies=["not json", json.dumps({"facts": [fact]})])
    out = await extract(make_client(fake), Chunk("about.md", 0, "I take my coffee black."))
    assert [c.text for c in out] == ["Takes coffee black"]
    body = fake.chat_bodies()[-1]
    assert body["format"] == EXTRACT_SCHEMA and body["options"]["temperature"] == 0 and body["options"]["num_predict"] == 4096
    assert "<<DOC " in body["messages"][1]["content"]
    assert await extract(make_client(FakeOllama(json_replies=["x", "y"])), Chunk("a.md", 0, "t")) == []
