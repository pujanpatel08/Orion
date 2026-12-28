"""Reminders every so many minutes or hours: "remind me to drink water every two hours", "stop reminding me to stretch"."""
from __future__ import annotations

import re
from dataclasses import dataclass

from .router import _NUM, _num, _title

SHORTEST = 5
LONGEST = 24 * 60
_EVERY = (rf"(?:(?:every|each) (?:(?P<half>half(?: an)? hour)|(?P<other>other hour)|(?P<andhalf>hour and a half)|(?P<couple>couple(?: of)? hours)|"
          rf"(?:{_NUM.replace('(', '(?P<n>', 1)} )?(?P<unit>minutes?|mins?|hours?|hrs?)(?P<more> and a half)?)|(?P<hourly>hourly))")
_SET = r"(?:remind me|(?:set|add|create|make)(?: me)? (?:a |an )?(?:repeating |recurring |hourly )?reminder)"
_LINK = r"(?:to|about|that|for)"
_FORMS = [re.compile(p, re.I) for p in (
    rf"{_SET},? {_EVERY},? {_LINK} (?P<text>.+)",
    rf"{_SET} {_LINK} (?P<text>.+?),? {_EVERY}(?P<rest>(?: .+)?)",
    rf"{_EVERY},? remind me {_LINK} (?P<text>.+)",
)]
_WINDOW = re.compile(r"\b(?:until|till|between|starting|from (?:\d|now)|for the next|except|only|during|while)\b", re.I)
_LIST = re.compile(r"(?:what are you reminding me (?:about|of|to do)|(?:what are |list |show(?: me)? )?my (?:repeating|recurring|hourly) reminders|"
                   r"what (?:repeating|recurring|hourly) reminders (?:do i have|are there|are on|are set))", re.I)
_STOP = re.compile(r"(?:stop|quit) reminding me(?: (?:to|about|that|of) (?P<what>.+?))?(?: every .+)?|"
                   r"(?:stop|cancel|delete|remove|turn off|clear) (?:all )?(?:the |my |that )?(?:(?P<which>.+?) )?(?:repeating|recurring|hourly) reminders?(?: (?:to|about|for) (?P<about>.+))?", re.I)


@dataclass(frozen=True)
class Interval:
    kind: str  # "set", "list", "stop" or "say" (one sentence, nothing to do)
    minutes: int = 0
    text: str = ""


def ask(text: str) -> Interval | None:
    """What `text` (already cleaned) asks for."""
    if _LIST.fullmatch(text):
        return Interval("list")
    if m := _STOP.fullmatch(text):
        return Interval("stop", text=m.group("what") or m.group("which") or m.group("about") or "")
    for rx in _FORMS:
        if m := rx.fullmatch(text):
            break
    else:
        return None
    g = m.groupdict()
    minutes = _minutes(g)
    if minutes is None or minutes > LONGEST:
        return None
    if _WINDOW.search(g["text"]) or _WINDOW.search(g.get("rest") or ""):
        return Interval("say", text="I can repeat that around the clock until you tell me to stop, but not between set times yet. Say it without the times if that works.")
    if (g.get("rest") or "").strip() or (what := _title(g["text"])) is None:
        return None
    if minutes < SHORTEST:
        return Interval("say", text=f"The shortest I can repeat is every {SHORTEST} minutes.")
    return Interval("set", minutes, what)


def _minutes(g: dict) -> int | None:
    if g["half"]:
        return 30
    if g["other"] or g["couple"]:
        return 120
    if g["andhalf"]:
        return 90
    if g["hourly"]:
        return 60
    n = _num(g["n"]) if g["n"] else 1
    if not n:
        return None
    if g["unit"].lower().startswith("m"):
        return None if g["more"] else n
    return n * 60 + (30 if g["more"] else 0)


def said(minutes: int) -> str:
    h, m = divmod(minutes, 60)
    if not h:
        return f"every {m} minutes"
    if not m:
        return "every hour" if h == 1 else f"every {h} hours"
    if m == 30:
        return "every hour and a half" if h == 1 else f"every {h} and a half hours"
    return f"every {h} hour{'' if h == 1 else 's'} and {m} minutes"


_SMALL = {"to", "the", "a", "an", "my", "me", "about", "some", "of", "for", "and", "that", "it", "all"}


def _words(s: str) -> set[str]:
    return {w.rstrip("s") or w for w in re.findall(r"\w+", s.lower())} - _SMALL


def pick(what: str, items: list[dict]) -> list[dict]:
    """The reminders `what` means: those that hold all its words. Nothing named means all of them."""
    want = _words(what)
    return [i for i in items if want <= _words(str(i.get("text") or ""))]
