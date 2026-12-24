"""Short follow-ups that need the last result: "open the first one", "show it in Finder", and list names."""
from __future__ import annotations

import re
from collections.abc import Iterable
from dataclasses import dataclass

_ORDINALS = {"first": 0, "1st": 0, "top": 0, "second": 1, "2nd": 1, "third": 2, "3rd": 2, "fourth": 3, "4th": 3, "fifth": 4, "5th": 4, "last": -1}
_THING = r"(?:one|file|result|document|doc|pdf|folder|image|photo|picture)"
_REF = (rf"(?:it|that|this|(?:the|that|this) {_THING}|(?:the )?(?P<nth>{'|'.join(_ORDINALS)})(?: {_THING})?|(?:number |the )?(?P<num>one|two|three|four|five|[1-9]))")
_NUMBERS = {w: i for i, w in enumerate("one two three four five".split())}
_REVEAL = re.compile(rf"(?:show|reveal|open|find|see)(?: me)? {_REF} in (?:the |my )?finder", re.I)
_OPEN = re.compile(rf"(?:open(?: up)?|pull up|launch|view|show(?: me)?) {_REF}(?: up)?(?: for me)?", re.I)


@dataclass(frozen=True)
class FollowUp:
    tool: str  # open_file or reveal_file
    path: str | None  # None: there is no such result


def paths(result: object) -> list[str]:
    """The paths in a find_files result, in the order the owner was given them."""
    files = result.get("files") if isinstance(result, dict) else None
    return [f["path"] for f in files or [] if isinstance(f, dict) and isinstance(f.get("path"), str) and f["path"]]


def follow_up(text: str, found: list[str]) -> FollowUp | None:
    """Which found file `text` (already cleaned) asks for. "It" is the top result; the card shows its name."""
    if not found:
        return None
    t = text.replace("’", "'")
    if m := _REVEAL.fullmatch(t):
        tool = "reveal_file"
    elif m := _OPEN.fullmatch(t):
        tool = "open_file"
    else:
        return None
    i = 0
    if m.group("nth"):
        i = _ORDINALS[m.group("nth").lower()]
    elif n := m.group("num"):
        i = int(n) - 1 if n.isdigit() else _NUMBERS[n.lower()]
    return FollowUp(tool, found[i] if i < len(found) else None)


def _stem(name: str) -> str:
    n = re.sub(r"\s+list$", "", " ".join(name.lower().split()))
    return re.sub(r"(?:ies|y|s)$", "", n)


def same_list(wanted: str, available: Iterable[object]) -> str | None:
    """The one list that is `wanted` in another form: "grocery" for "Groceries", "shopping" for "Shopping List"."""
    hits = [a for a in available if isinstance(a, str) and _stem(a) and _stem(a) == _stem(wanted)]
    return hits[0] if len(hits) == 1 else None
