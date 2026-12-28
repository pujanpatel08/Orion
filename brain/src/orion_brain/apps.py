"""Other apps by name: what they hold, one thing in them, or one of their menu commands."""
from __future__ import annotations

import re
from dataclasses import dataclass

from .places import _key, closest, said_list

_KINDS = {k: k for k in ("note", "playlist", "album", "folder", "list", "document", "window", "tab", "track", "contact", "person", "shortcut", "workbook",
                         "presentation", "project", "account", "mailbox", "calendar", "group", "library", "reminder")}
_KINDS |= {"people": "person", "contacts": "person", "contact": "person", "song": "track", "songs": "track", "spreadsheet": "workbook", "spreadsheets": "workbook",
           "slideshow": "presentation", "mailboxes": "mailbox", "libraries": "library", "page": "tab", "pages": "tab"}
_PLURAL = {**{k + "s": v for k, v in _KINDS.items()}, **_KINDS}
_KIND = "(?P<kind>" + "|".join(sorted(_PLURAL, key=len, reverse=True)) + ")"
_APP = r"(?P<app>(?!(?:in|on|from|the) )[\w.&+'’-]+(?: [\w.&+'’-]+){0,3}?)"
_IN = rf"(?: (?:in|on|from) (?:the )?{_APP}(?: app)?)"
_READ = [re.compile(p, re.I) for p in (
    rf"(?:what|which) {_KIND} (?:do i have|have i got|are there|are)(?: open)?{_IN}(?: right now)?",
    rf"how many {_KIND} (?:do i have|have i got|are there|are)(?: open)?{_IN}(?: right now)?",
    rf"(?:list|show me|read me) (?:all )?(?:my |the )?(?:open )?{_KIND}{_IN}",
    r"(?:what|which|how many) (?P<kind>windows|tabs|pages) (?:do i have|have i got|are)(?: open)?(?: right now)?",
    r"(?:list|show me|read me) (?:all )?(?:my |the )?open (?P<kind>windows|tabs|pages)",
)]
_VERBS = {"show": "show", "show me": "show", "open": "show", "pull up": "show", "bring up": "show", "go to": "show", "find": "show",
          "play": "play", "put on": "play", "duplicate": "duplicate", "copy": "duplicate", "delete": "delete", "remove": "delete", "trash": "delete"}
_VERB = "(?P<verb>" + "|".join(sorted(_VERBS, key=len, reverse=True)) + ")"
_NAME = r"(?P<name>[^\n]{1,80}?)"
_ACT = [re.compile(p, re.I) for p in (rf"{_VERB} (?:my |the )?{_NAME} {_KIND}{_IN}", rf"{_VERB} (?:my |the )?{_KIND} (?:called |named ){_NAME}{_IN}")]
_PRESS = r"(?:choose|click(?: on)?|select|pick|press)"
_FROM = r"(?: (?:from|in|under) the (?P<menu>[\w ]{1,20}?) menu)?"
_MENU = [re.compile(p, re.I) for p in (
    rf"in (?:the )?{_APP}(?: app)?,? {_PRESS} (?:the )?{_NAME}{_FROM}",
    rf"{_PRESS} (?:the )?{_NAME} (?:from|in|under) the (?P<menu>[\w ]{{1,20}}?) menu",
    rf"{_PRESS} (?:the )?{_NAME}{_FROM}{_IN}",
)]
_LOOSE = re.compile(r"in (?:the )?(?P<app>[\w.&+'’-]+(?: [\w.&+'’-]+){0,2}?),? (?P<name>[a-z][^\n]{2,60})", re.I)
_MINE = re.compile(r"\b(?:do i have|have i got|my)\b", re.I)
_BROWSER_FIRST = re.compile(r"in (?P<b>(?:google )?chrome|safari),? (?P<rest>(?:open|go to|pull up|close) .+)", re.I)
_FILLER = re.compile(r"^(?:please )?(?:(?:open|make|create|start|add|go|do|use|turn on|turn off|toggle) )?(?:(?:a|an|the|my) )?", re.I)
_NOT_NAMES = {"it", "this", "that", "a", "an", "new", "my", "the", "first", "last", "latest"}


@dataclass(frozen=True)
class Ask:
    kind: str
    app: str = ""  # empty: the app in front, or the browser for tabs
    act: str = ""  # empty: only look. Else show, play, duplicate, delete or menu
    name: str = ""
    menu: str = ""
    loose: bool = False  # maybe not about an app at all: anything short of an exact menu command falls through
    sure: bool = False  # "do I have" or "my": an unknown app is worth saying so


def maybe(text: str) -> Ask | None:
    """"In Preview, export as PDF": an app and a command, or just a sentence that starts with "in"."""
    m = _LOOSE.fullmatch(text)
    return Ask("menu item", m.group("app"), "menu", m.group("name"), loose=True) if m else None


def ask(text: str) -> Ask | None:
    """What `text` (already cleaned) asks for."""
    for rx in _READ:
        if m := rx.fullmatch(text):
            return Ask(_PLURAL[m.group("kind").lower()], m.groupdict().get("app") or "", sure=bool(_MINE.search(text)))
    for rx in _MENU:
        if m := rx.fullmatch(text):
            g = m.groupdict()
            return Ask("menu item", g.get("app") or "", "menu", g["name"], g.get("menu") or "")
    for rx in _ACT:
        if (m := rx.fullmatch(text)) and not set(m.group("name").lower().split()) <= _NOT_NAMES:
            return Ask(_PLURAL[m.group("kind").lower()], m.group("app"), _VERBS[m.group("verb").lower()], m.group("name"))
    return None


def turned(text: str) -> str | None:
    """"In Chrome, open youtube.com" the usual way round."""
    m = _BROWSER_FIRST.fullmatch(text)
    return f"{m.group('rest')} in {m.group('b')}" if m else None


def _last(path: str) -> str:
    return path.split(" > ")[-1]


def pick(a: Ask, names: list[str]) -> list[str]:
    """The names `a` can mean. For a menu command these are whole paths, like "File > Export as PDF…"."""
    names = list(dict.fromkeys(names))
    if a.act != "menu":
        return closest(a.name, [(n, n) for n in names])
    if a.menu:
        names = [n for n in names if _key(a.menu) in [_key(part) for part in n.split(" > ")[:-1]]]
    said = [a.name, _FILLER.sub("", a.name)]
    for s in said:
        if hits := [n for n in names if _key(s) in (_key(_last(n)), _key(n))]:
            return hits
    return [] if a.loose else closest(said[1], [(n, _last(n)) for n in names])


def listing(a: Ask, app: str, names: list[str], total: int) -> str:
    many = {"person": "contacts", "library": "libraries", "mailbox": "mailboxes"}.get(a.kind, a.kind + "s")
    where = f" {'open ' if a.kind in ('window', 'tab', 'document') else ''}in {app}"
    if not names:
        return f"There are no {many}{where}."
    names = [" ".join(n.split())[:80] for n in names]
    n = f"{total} {many if total != 1 else many[:-1] if a.kind not in ('person', 'library', 'mailbox') else a.kind}"
    more = said_list(names, 8) if total <= len(names) else f"{', '.join(names[:8])}, and {total - 8} more"
    return f"{n}{where}: {more}."


def why_not(error: str | None, a: Ask) -> str:
    app = a.app or "that app"
    match error:
        case "declined" | "cancelled" | "no answer": return "Okay, I left it."
        case "not allowed": return f"I stay out of {app}." if a.act != "menu" or not a.name.lower().startswith("send") else "I don't press Send from a menu. Tell me who and what instead."
        case "that command is greyed out": return f"{a.name} is greyed out in {app} right now."
        case "more than one has that name": return f"More than one {a.kind} in {app} has that name, so I left them alone."
        case "that app isn't open": return f"{app} isn't open."
        case "that app can't be asked that": return f"{app} doesn't let other apps {'do that' if a.act else 'see that'}."
        case "automation is off for that app": return f"Orion isn't allowed to control {app}. Allow it in Privacy & Security → Automation."
        case "no browser is open": return "No browser is open."
        case "the browser didn't answer": return "The browser didn't answer."
        case "no such app": return f"I can't find an app called {a.app}." if a.app else "No app is in front."
        case "timed out": return f"{app} took too long to answer."
        case _: return "That didn't work."
