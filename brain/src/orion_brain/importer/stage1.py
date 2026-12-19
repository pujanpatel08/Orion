"""Deterministic parser for Claude-memory style lines."""
from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import PurePosixPath

from .sources import SourceItem

STATED = re.compile(r"^- \[stated\]\s*(.+)$")
DATED = re.compile(r"^\[(\d{4}-\d{2}-\d{2}|unknown)\] - (.+)$")


@dataclass(frozen=True)
class Candidate:
    category: str
    text: str
    evidence: str
    confidence: float
    sensitive: bool
    valid_from: str | None
    source_id: str
    chunk_index: int
    chunk_text: str


def category_hint(source_id: str) -> str:
    p = PurePosixPath(source_id)
    if p.name == "profile.md":
        return "identity"
    if p.name == "preferences.md":
        return "assistant_instruction"
    dirs = set(p.parts[:-1])
    for d, cat in (("areas", "project"), ("people", "person"), ("topics", "interest")):
        if d in dirs:
            return cat
    return "other"


def parse_claude_lines(item: SourceItem) -> tuple[list[Candidate], str]:
    cat = category_hint(item.source_id)
    cands: list[Candidate] = []
    rest: list[str] = []
    for raw in item.text.splitlines():
        line = raw.strip()
        m = STATED.match(line)
        d = None if m else DATED.match(line)
        if m or d:
            text, valid_from = (m.group(1), None) if m else (d.group(2), None if d.group(1) == "unknown" else d.group(1))
            cands.append(Candidate(cat, text.strip(), line, 0.9, False, valid_from, item.source_id, 0, item.text))
        else:
            rest.append(raw)
    if all(not r.strip() or r.lstrip().startswith("#") for r in rest):
        return cands, ""
    return cands, "\n".join(rest).strip()
