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
# Where a thing lives when no app is said.
_HOME = {"note": "Notes", "reminder": "Reminders"}
_ONE = r"(?P<kind>note|reminder|document|presentation|track|song|person|contact|shortcut|playlist)"
_THE = r"(?:my |the |our )"
_WHICH = rf"(?:{_THE}?{_NAME} {_ONE}|{_THE}?{_ONE.replace("kind", "kind2")} (?:called |named |titled |about |on |for ){_NAME.replace("name", "name2")})"
_OPT_IN = rf"(?: (?:in|from) (?:the )?{_APP}(?: app)?)?"
_MID_IN = _OPT_IN.replace("<app>", "<app2>")
_ALOUD = [re.compile(p, re.I) for p in (
    rf"(?:read me out|read me|read out|read|tell me)(?: what's (?:in|on))? {_WHICH}{_OPT_IN}(?: out loud| aloud| to me)?",
    rf"what(?:'s| is|s) (?:in|on) {_WHICH}{_OPT_IN}",
    rf"what (?:does|do) {_WHICH}{_MID_IN} say{_OPT_IN}",
)]
_ABOUT = [re.compile(p, re.I) for p in (
    rf"(?:summari[sz]e|sum up|explain|translate|proofread|review|give me (?:a |the )?(?:summary|gist) of) {_WHICH}{_OPT_IN}(?: (?:to|into|for|as) .{{1,60}})?",
    rf"what (?:does|do) {_WHICH}{_OPT_IN} say about .{{1,80}}",
)]
_TEXT = ("plaintext", "text", "text object", "body", "lyrics")


@dataclass(frozen=True)
class Ask:
    kind: str
    app: str = ""  # empty: the app in front, or the browser for tabs
    act: str = ""  # empty: only look. Else show, play, duplicate, delete, menu, read (say it) or about (answer from it)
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
    text = text.replace("’", "'")
    for act, patterns in (("read", _ALOUD), ("about", _ABOUT)):
        for rx in patterns:
            if (m := _read(rx, text)) and not set(m[1].lower().split()) <= _NOT_NAMES:
                kind = _PLURAL[m[0].lower()]
                if app := m[2] or _HOME.get(kind, ""):
                    return Ask(kind, app, act, m[1])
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


def _read(rx: re.Pattern[str], text: str) -> tuple[str, str, str] | None:
    if (m := rx.fullmatch(text)) is None:
        return None
    g = m.groupdict()
    return g.get("kind") or g.get("kind2") or "", g.get("name") or g.get("name2") or "", g.get("app") or g.get("app2") or ""


def content(fields: dict) -> str:
    """What was read: the text itself, and whatever short facts came with it."""
    text = next((str(fields[f]) for f in _TEXT if str(fields.get(f) or "").strip()), "")
    facts = [f"{k}: {v}" for k, v in fields.items() if k not in _TEXT and str(v).strip() and str(v) != "false"]
    return "\n".join([*([text] if text else []), *facts])


def aloud(name: str, fields: dict, limit: int = 900) -> str:
    """The text as Orion says it. A note repeats its own title on the first line."""
    text = content(fields).strip()
    first, _, rest = text.partition("\n")
    if first.strip().lower() == name.strip().lower():
        text = rest.strip()
    if not text:
        return f"{name} is empty."
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    said = " ".join(ln if ln[-1] in ".!?:;," else ln + "." for ln in lines)
    if len(said) > limit:
        said = said[:limit].rsplit(" ", 1)[0] + "... That's the first part. Ask me to summarize it for the rest."
    return f"{name}: {said}"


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
        case "that one is locked": return f"That {a.kind} is locked, so I can't read it."
        case "that app isn't open": return f"{app} isn't open."
        case "that app can't be asked that": return f"{app} doesn't let other apps {'do that' if a.act else 'see that'}."
        case "automation is off for that app": return f"Orion isn't allowed to control {app}. Allow it in Privacy & Security → Automation."
        case "no browser is open": return "No browser is open."
        case "the browser didn't answer": return "The browser didn't answer."
        case "no such app": return f"I can't find an app called {a.app}." if a.app else "No app is in front."
        case "timed out": return f"{app} took too long to answer."
        case _: return "That didn't work."
