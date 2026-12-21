from __future__ import annotations

import re

from .checks import SNARK_RE, check, normalize, strip_opener
from .plaintext import plain_text

# Where a jab can be cut off an answer: ", and", ", but", "; " or a dash before it.
_CLAUSE_RE = re.compile(r"(?:,\s*(?:and|but|though|so)\s+|;\s*|\s+[-\u2013\u2014]\s+)")


def _cut_jab(sentence: str) -> str | None:
    """The sentence with a trailing jab clause removed, or None when nothing clean is left."""
    t = normalize(sentence)
    m = SNARK_RE.search(t)
    if not m:
        return None
    cuts = [c.start() for c in _CLAUSE_RE.finditer(t, 0, m.start())]
    if not cuts:
        return None
    head = t[:cuts[-1]].rstrip(" ,;")
    if not head or check(head).any():
        return None
    return head if head[-1] in ".!?" else head + "."


# `.`, `!` or `?` (plus closing quotes/brackets, curly quotes included since the model
# sometimes emits them) followed by whitespace, or a newline.
_BOUNDARY_RE = re.compile(r"[.!?][\"')\]\u201d\u2019]*(?=\s)|(?=\n)")


def _cut(text: str) -> tuple[list[str], str]:
    """Split text into complete raw sentences and the unfinished remainder."""
    out: list[str] = []
    pos = 0
    for m in _BOUNDARY_RE.finditer(text):
        piece = text[pos:m.end()].strip()
        pos = m.end()
        if piece:
            out.append(piece)
    return out, text[pos:]


def split_sentences(text: str) -> list[str]:
    done, rest = _cut(text)
    rest = rest.strip()
    return done + ([rest] if rest else [])


class SentenceFilter:
    def __init__(self, grounding: str = "", actions_done: list[str] | tuple[str, ...] = ()) -> None:
        self.grounding = grounding
        self.actions_done = actions_done
        self.emitted = 0
        self.dropped = 0
        self._buf = ""

    def _judge(self, sentences: list[str]) -> list[str]:
        out: list[str] = []
        for s in sentences:
            s = plain_text(strip_opener(s.strip()))
            if not s:
                continue
            hits = check(s, self.grounding, self.actions_done)
            if hits.any():
                head = _cut_jab(s) if hits.snark and not (hits.banned or hits.action or hits.tool or hits.memory) else None
                if head:
                    self.emitted += 1
                    out.append(head)
                else:
                    self.dropped += 1
            else:
                self.emitted += 1
                out.append(s)
        return out

    def feed(self, delta: str) -> list[str]:
        done, self._buf = _cut(self._buf + delta)
        return self._judge(done)

    def finish(self) -> list[str]:
        rest, self._buf = self._buf.strip(), ""
        return self._judge([rest]) if rest else []
