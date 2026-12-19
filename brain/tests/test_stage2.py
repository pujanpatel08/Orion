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


def test_chunks_cut_before_markdown_headings():
    sections = [f"## Section {s}\n" + "\n".join(f"Line {s}.{i} " + "y" * 60 for i in range(15)) for s in range(4)]
    chunks = chunk_prose([SourceItem("about.md", "\n".join(sections))])
    assert len(chunks) > 1
    assert all(c.text.startswith(("## Section", "### file: ")) for c in chunks)


def test_no_chunk_is_only_the_overlap_line():
    lines = ["a" * 4000, "b" * 4000, "c" * 4000]
    chunks = chunk_prose([SourceItem("a.md", "\n".join(lines))])
    texts = [c.text for c in chunks]
    assert all(len(t) <= 7000 for t in texts)
    assert len(texts) == len(set(texts))
    assert all(texts[i] not in texts[i - 1] for i in range(1, len(texts)))


@pytest.mark.anyio
async def test_out_of_range_confidence_is_clamped():
    fact = {"category": "preference", "text": "Takes coffee black", "evidence": "I take my coffee black.",
            "confidence": 1.7, "sensitive": False, "valid_from": None}
    fake = FakeOllama(json_replies=[json.dumps({"facts": [fact, {**fact, "confidence": -0.2}]})])
    out = await extract(make_client(fake), Chunk("about.md", 0, "I take my coffee black."))
    assert [c.confidence for c in out] == [1.0, 0.0]
