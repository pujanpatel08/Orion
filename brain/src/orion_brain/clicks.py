"""Scrolling, clicking and typing in the window in front: "scroll down", "click the Save button", "type hello in the search box"."""
from __future__ import annotations

import re
from dataclasses import dataclass

from .apps import _APP, _IN, _NOT_NAMES
from .people import start
from .places import closest
from .router import _clean

_NAME = r"(?P<name>[^\n]{1,80}?)"
_KINDS = {"button": "button", "link": "link", "checkbox": "checkbox", "check box": "checkbox", "switch": "checkbox", "toggle": "checkbox", "tab": "tab", "option": "option"}
_KIND = "(?P<kind>" + "|".join(sorted(_KINDS, key=len, reverse=True)) + ")"
_THING = r"(?:page|document|window|list|screen|article|website|site|chat|conversation|file)"
_SCROLL = [re.compile(p, re.I) for p in (
    rf"(?:scroll|page)(?: (?P<to>down|up))?(?: (?:a (?:bit|little|page)|some|more|again|further|a bit more|a little more))?(?: (?:on |in )?(?:the|this|my) {_THING})?(?:{_IN})?",
    rf"(?:scroll|go|jump|take me)(?: (?:back|all the way|down|up)){{0,3}} to the (?:very )?(?P<to>top|bottom|end|start|beginning)(?: of (?:the|this|my) {_THING})(?:{_IN})?",
    rf"scroll(?: (?:back|all the way|down|up)){{0,3}} to the (?:very )?(?P<to>top|bottom|end|start|beginning)(?:{_IN})?",
)]
_CLICK = [re.compile(p, re.I) for p in (
    rf"(?:click(?: on)?|tap(?: on)?|press|hit|push|select|choose) (?:the |my )?{_NAME} {_KIND}(?:{_IN})?",
    rf"(?:click(?: on)?|tap on) (?:the |my )?{_NAME}",
)]
_FIELD = r"(?:the |my )?(?P<name>[^\n]{1,40}?) (?:field|box|bar|area)"
_TYPE = [re.compile(p, re.I | re.S) for p in (
    rf"(?:type|enter|put|write)(?: in| out)?:? (?P<text>.+?) (?:in|into|on) {_FIELD}(?:{_IN})?",
    rf"fill(?: in| out)? {_FIELD}(?:{_IN})? with (?P<text>.+)",
    r"type(?! of\b)(?: in| out)?:? (?P<text>.+)",
)]
_TAIL_APP = re.compile(rf"(?P<text>.+) (?:in|into) (?:the )?{_APP}(?: app)?[.!?]?", re.I | re.S)
_RETURN = re.compile(r",?(?: and)?(?: then)? (?:press|hit) (?:enter|return)[.!]?$", re.I)


@dataclass(frozen=True)
class Press:
    act: str  # "scroll", "click" or "type"
    name: str = ""  # the button or field; for a scroll, up, down, top or bottom
    kind: str = ""
    app: str = ""  # empty: the app in front
    text: str = ""
    whole: str = ""  # what to type if `app` turns out to be part of the words
    enter: bool = False  # Return was asked for, which Orion leaves to the owner


def ask(raw: str) -> Press | None:
    text = _clean(raw).replace("’", "'")
    for rx in _SCROLL:
        if m := rx.fullmatch(text):
            to = (m.group("to") or "down").lower()
            return Press("scroll", {"end": "bottom", "start": "top", "beginning": "top"}.get(to, to), app=m.groupdict().get("app") or "")
    for rx in _CLICK:
        if (m := rx.fullmatch(text)) and not set(m.group("name").lower().split()) <= _NOT_NAMES and len(m.group("name").split()) <= 8:
            g = m.groupdict()
            if "kind" not in g and re.search(r" (?:in|from|under) ", m.group("name"), re.I):
                return None  # "click zoom in in Preview" is a menu command, or a button there
            return Press("click", g["name"], _KINDS.get((g.get("kind") or "").lower(), ""), g.get("app") or "")
    said = start(raw)
    cut = _RETURN.sub("", said)
    for i, rx in enumerate(_TYPE):
        if m := rx.fullmatch(cut):
            g = m.groupdict()
            words, enter = _bare(g["text"]), cut != said
            if not words:
                return None
            if i < 2:
                return Press("type", g["name"], app=g.get("app") or "", text=words, enter=enter)
            if t := _TAIL_APP.fullmatch(cut[m.start("text"):]):
                return Press("type", app=t.group("app").rstrip(".!?"), text=_bare(t.group("text")), whole=words, enter=enter)
            return Press("type", text=words, enter=enter)
    return None


def _bare(text: str) -> str:
    return text.strip().strip("\"“”").strip()


def pick(name: str, kind: str, items: object) -> list[dict]:
    """The buttons `name` can mean, or for typing the field: the one named, the one with the cursor, or the only one."""
    there = [i for i in items if isinstance(i, dict) and i.get("name")] if isinstance(items, list) else []
    if kind == "field" and not name:
        return [i for i in there if i.get("focused")][:1] or (there if len(there) == 1 else [])
    if kind and kind != "field" and any(i.get("kind") == kind for i in there):
        there = [i for i in there if i.get("kind") == kind]
    hits = closest(name, [(n, str(i["name"])) for n, i in enumerate(there)])
    found = [there[n] for n in hits]
    if kind == "field" and len(found) > 1:
        found = [i for i in found if i.get("focused")] or found
    return found
