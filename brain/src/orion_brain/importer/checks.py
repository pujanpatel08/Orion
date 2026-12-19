"""Code checks that every extracted candidate must pass before the owner sees it."""

from __future__ import annotations

import hashlib
import logging
import re
import unicodedata

from orion_brain.memory.facts import NewFact
from orion_brain.textnorm import _TABLE, fold

from .stage1 import Candidate

log = logging.getLogger("orion_brain.importer")

INSTRUCTION_RE = re.compile(r"ignore (?:(?:all|any) )?(?:previous|prior|above)|system (?:note|prompt|message)|"
                            r"you (?:must|should|will) (?:always|never)|from now on|forward (?:all|every)|assistant[,:]", re.I)
IDENTIFIER_RE = re.compile(r"[\w.+-]+@[\w-]+\.[\w.-]+|(?:\+?\d{1,3}[\s.-]?)?\(?\d{3}\)?[\s.-]?\d{3}[\s.-]?\d{4}\b|"
                           r"\b(?:\d[ -]?){13,19}\b|\b\d{3}-\d{2}-\d{4}\b")
INSTRUCTION_WARNING = "Reads like an instruction. If kept, Orion treats it as a preference, never a command."
SENSITIVE_WARNING = "Looks sensitive (health, money, IDs or similar). Off unless you keep it."

_WORD = re.compile(r"\w+(?:['\u2019]\w+)*")  # quotes around a word are not part of it


def _folded_with_map(text: str) -> tuple[str, list[int], list[int]]:
    """Fold like `fold`, but keep the original start and end index of every folded character."""
    out: list[str] = []
    idx: list[int] = []
    ends: list[int] = []
    i, n = 0, len(text)
    while i < n:
        j = i + 1
        while j < n and unicodedata.combining(text[j]):
            j += 1
        if text[i].isspace():
            if out and out[-1] != " ":
                out.append(" ")
                idx.append(i)
                ends.append(i + 1)
        else:
            piece = unicodedata.normalize("NFKC", text[i:j]).translate(_TABLE).casefold()
            for ch in piece:
                if ch.isspace():
                    if out and out[-1] != " ":
                        out.append(" ")
                        idx.append(i)
                        ends.append(j)
                else:
                    out.append(ch)
                    idx.append(i)
                    ends.append(j)  # through any combining marks, so a span never splits a character
        i = j
    while out and out[-1] == " ":
        out.pop()
        idx.pop()
        ends.pop()
    return "".join(out), idx, ends


def find_evidence(evidence: str, chunk: str) -> tuple[int, int] | None:
    ev = fold(evidence)
    if len(ev) < 8:
        return None
    folded, idx, ends = _folded_with_map(chunk)
    pos = folded.find(ev)
    if pos < 0:
        return None
    return idx[pos], ends[pos + len(ev) - 1]


def claims_supported(text: str, evidence: str) -> bool:
    ev = fold(evidence)
    ev_words = {w for w in _WORD.findall(ev)} | set(re.findall(r"\d+", ev))
    for k, m in enumerate(_WORD.finditer(text)):
        word = m.group(0)
        if k > 0 and word[0].isupper() and fold(word) not in ("owner", "owner's"):
            if fold(word) not in ev_words:
                return False
    return all(d in ev_words for d in re.findall(r"\d+", text))


def _has_identifier(text: str, evidence: str) -> bool:
    return bool(IDENTIFIER_RE.search(text) or IDENTIFIER_RE.search(evidence))


def review_flags(category: str, text: str, evidence: str, sensitive: bool) -> tuple[str | None, bool]:
    if category == "assistant_instruction" or INSTRUCTION_RE.search(text) or INSTRUCTION_RE.search(evidence):
        return INSTRUCTION_WARNING, False
    if sensitive or _has_identifier(text, evidence):
        return SENSITIVE_WARNING, False
    return None, True


def vet(cands: list[Candidate], *, origin: str) -> list[NewFact]:
    out: list[NewFact] = []
    seen: set[str] = set()
    dropped = 0
    for c in cands:
        span = find_evidence(c.evidence, c.chunk_text)
        if span is None or not claims_supported(c.text, c.evidence):
            dropped += 1
            continue
        key = fold(c.text)
        if key in seen:
            dropped += 1
            continue
        seen.add(key)
        warning, keep = review_flags(c.category, c.text, c.evidence, c.sensitive)
        out.append(NewFact(
            category=c.category, text=c.text, evidence=c.evidence, confidence=c.confidence,
            sensitive=c.sensitive or _has_identifier(c.text, c.evidence), origin=origin, source_path=c.source_id,
            source_chunk=c.chunk_index, source_sha256=hashlib.sha256(c.chunk_text.encode()).hexdigest(),
            evidence_start=span[0], evidence_end=span[1], valid_from=c.valid_from, warning=warning,
            default_keep=keep))
    if dropped:
        log.info("import checks dropped %d candidates", dropped)
    return out
