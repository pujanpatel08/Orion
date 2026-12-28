"""Folders and projects by name: "open my garden project", "where's my taxes folder", "what projects do I have"."""
from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass
from difflib import SequenceMatcher
from pathlib import PurePosixPath

_KIND = r"(?P<kind>projects?|folders?|director(?:y|ies)|repos?(?:itor(?:y|ies))?)"
_FINDER = r"(?: in (?:the |my )?finder)?"
_NAME = r"(?P<name>[\w&.'’+-]+(?: [\w&.'’+-]+){0,4}?)"
_OPEN = re.compile(rf"(?:open(?: up)?|pull up|go to|show(?: me)?|bring up|launch) (?:the |my )?(?:{_NAME} {_KIND}|{_KIND.replace('kind', 'kind2')} (?:called |named ){_NAME.replace('name', 'name2')}){_FINDER}", re.I)
_WHERE = re.compile(rf"(?:where(?:'s| is|s)|find|locate) (?:the |my )?{_NAME} {_KIND}", re.I)
_LIST = re.compile(r"(?:(?:what|which)(?: are)?(?: (?:all )?my)? projects(?: do i have| are there| have i got| am i working on)?|(?:list|show(?: me)?|read me)(?: all)? (?:my |the )?projects|my projects)", re.I)
_BARE = re.compile(rf"(?:open(?: up)?|pull up|go to|show(?: me)?|bring up) (?:the |my )?(?P<name>downloads|documents){_FINDER}", re.I)
# "The new folder" and "the first project" are not names.
_NOT_A_NAME = {"a", "an", "new", "first", "second", "third", "last", "latest", "newest", "other", "same", "this", "that", "these", "all", "any",
               "every", "some", "and", "then", "to", "in", "on", "with", "for", "it", "current", "which", "what", "shared", "from", "of"}
STANDARD = {n: f"~/{n.capitalize()}" for n in ("downloads", "documents", "desktop", "pictures", "movies", "music", "public")} | {"photos": "~/Pictures", "download": "~/Downloads"}


@dataclass(frozen=True)
class Place:
    kind: str  # "project" or "folder"
    name: str = ""  # empty: list the projects
    where: bool = False  # say where it is, open nothing


def ask(text: str) -> Place | None:
    """What `text` (already cleaned) asks for."""
    t = text.replace("’", "'").replace("Where's", "where's")
    if _LIST.fullmatch(t):
        return Place("project")
    if m := _BARE.fullmatch(t):
        return Place("folder", m.group("name"))
    if m := _OPEN.fullmatch(t):
        name, kind = m.group("name") or m.group("name2"), m.group("kind") or m.group("kind2")
    elif m := _WHERE.fullmatch(t):
        name, kind = m.group("name"), m.group("kind")
    else:
        return None
    if kind.lower().endswith("s") or set(name.lower().split()) & _NOT_A_NAME:
        return None
    return Place("folder" if kind.lower()[0] in "fd" else "project", name, m.re is _WHERE)


def _key(s: str) -> str:
    s = unicodedata.normalize("NFKD", s).casefold()
    return "".join(c for c in s if c.isalnum())


def match(name: str, paths: list[str]) -> list[str]:
    """The paths called `name`: the exact ones, else those that start with it or hold it, else close spellings
    (speech mishears names). Several mean the owner has to choose."""
    return closest(name, [(p, PurePosixPath(p).name) for p in paths])


def closest(name: str, options: list[tuple[str, str]]) -> list[str]:
    """The same for anything with a name: (what to give back, what it is called)."""
    want = _key(name)
    if not want:
        return []
    keyed = [(p, _key(n)) for p, n in options]
    for rule in (lambda k: k == want, lambda k: k.startswith(want), lambda k: len(want) > 2 and want in k,
                 lambda k: len(want) > 3 and SequenceMatcher(None, k, want).ratio() >= 0.7):
        if hits := [p for p, k in keyed if k and rule(k)]:
            return hits
    return []


def said_list(names: list[str], most: int = 12) -> str:
    shown = names[:most]
    if len(names) > most:
        return f"{', '.join(shown)}, and {len(names) - most} more"
    return shown[0] if len(shown) == 1 else f"{', '.join(shown[:-1])} and {shown[-1]}"
