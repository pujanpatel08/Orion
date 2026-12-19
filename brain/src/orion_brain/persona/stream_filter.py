from __future__ import annotations

import re

from .checks import check, strip_opener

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
    def __init__(self, grounding: str = "") -> None:
        self.grounding = grounding
        self.emitted = 0
        self.dropped = 0
        self._buf = ""

    def _judge(self, sentences: list[str]) -> list[str]:
        out: list[str] = []
        for s in sentences:
            s = strip_opener(s.strip())
            if not s:
                continue
            if check(s, self.grounding).any():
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
