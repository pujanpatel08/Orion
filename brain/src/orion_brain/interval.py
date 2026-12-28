"""Reminders every so many minutes or hours: "remind me to drink water every two hours", "stop reminding me to stretch"."""
from __future__ import annotations

import re
from dataclasses import dataclass, replace
from datetime import datetime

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
_NO_WINDOW = "I didn't catch the times. Say them like \"from 9 to 5\" or \"until 6 pm\"."
_PLAIN_EVERY = r"\b(?:every|each|hourly)\b"
_WINDOW = re.compile(r"\b(?:until|till|between|starting|from (?:\d|now)|for the next|except|only|during|while)\b", re.I)
_T = r"(?:noon|midnight|\d{1,2}(?::\d{2})?(?: ?[ap]\.?m\b\.?)?|(?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)(?: ?[ap]\.?m\b\.?)?)"
_DAYS = r"(?:on |only on |during )?(?:weekdays|work ?days|the (?:work ?)?week)(?: only)?"
_CUTS = [re.compile(rf",? {p}(?=,|$| remind\b| to\b| about\b| that\b| every\b| on\b| from\b| between\b| until\b| till\b)", re.I) for p in (
    rf"(?:from (?P<a>{_T}) (?:to|until|till) (?P<b>{_T})|between (?P<a2>{_T}) and (?P<b2>{_T}))",
    rf"(?:until|till) (?P<until>{_T})(?: today| tonight)?",
    rf"for (?:the next )?(?:{_NUM.replace('(', '(?P<n>', 1)} )?(?P<unit>minutes?|hours?)",
    rf"(?P<days>{_DAYS})",
)]
_LIST = re.compile(r"(?:what are you reminding me (?:about|of|to do)|(?:what are |list |show(?: me)? )?my (?:repeating|recurring|hourly) reminders|"
                   r"what (?:repeating|recurring|hourly) reminders (?:do i have|are there|are on|are set))", re.I)
_STOP = re.compile(r"(?:stop|quit) reminding me(?: (?:to|about|that|of) (?P<what>.+?))?(?: every .+)?|"
                   r"(?:stop|cancel|delete|remove|turn off|clear) (?:all )?(?:the |my |that )?(?:(?P<which>.+?) )?(?:repeating|recurring|hourly) reminders?(?: (?:to|about|for) (?P<about>.+))?", re.I)


@dataclass(frozen=True)
class Interval:
    kind: str  # "set", "list", "stop" or "say" (one sentence, nothing to do)
    minutes: int = 0
    text: str = ""
    start: int | None = None  # minutes after midnight
    end: int | None = None
    weekdays: bool = False
    for_minutes: int | None = None  # how long until it stops by itself


def _clock(said: str) -> tuple[int, bool]:
    """Minutes after midnight, and whether "am" or "pm" was said."""
    t = said.lower().replace(".", "").strip()
    if t in ("noon", "midnight"):
        return (720 if t == "noon" else 0), True
    m = re.fullmatch(r"(\w+?)(?::(\d\d))? ?([ap]m)?", t)
    hour = _num(m.group(1)) if m else None
    if hour is None or hour > 23 or int(m.group(2) or 0) > 59 or (m.group(3) and not 1 <= hour <= 12):
        raise ValueError(said)
    if m.group(3):
        hour = hour % 12 + (12 if m.group(3) == "pm" else 0)
    return hour * 60 + int(m.group(2) or 0), bool(m.group(3)) or hour > 12 or hour == 0


def _hours(a: str, b: str) -> tuple[int, int]:
    """"9 to 5" is a working day: a start from 1 to 6 is the afternoon, and the end is the next such time after it."""
    (start, sure), (end, end_sure) = _clock(a), _clock(b)
    if not sure and start < 7 * 60:
        start += 720
    if not end_sure:
        end = next((e for e in (end, end + 720) if start < e < 1440), end % 720)
    if start == end:
        raise ValueError(b)
    return start, end


def _until(said: str, now: datetime) -> int:
    """Minutes from now to that time today."""
    at, sure = _clock(said)
    here = now.hour * 60 + now.minute
    if said.lower() == "midnight":
        at = 1440
    elif not sure:
        at = next((x for x in (at, at + 720) if x > here), at)
    return at - here


def clock(minutes: int) -> str:
    if minutes in (0, 1440):
        return "midnight"
    if minutes == 720:
        return "noon"
    h, m = divmod(minutes, 60)
    return f"{(h - 1) % 12 + 1}{f':{m:02}' if m else ''} {'am' if h < 12 else 'pm'}"


def ask(text: str, now: datetime | None = None) -> Interval | None:
    """What `text` (already cleaned) asks for."""
    now = now or datetime.now().astimezone()
    if not re.search(_PLAIN_EVERY, text, re.I) or "remind" not in text.lower():
        return _ask(text)
    found: dict = {}
    for rx in _CUTS:
        if m := rx.search(text):
            found |= {k: v for k, v in m.groupdict().items() if v}
            text = (text[:m.start()] + text[m.end():]).strip(" ,")
    a = _ask(text)
    if a is None or a.kind != "set" or not found:
        return a
    try:
        if first := found.get("a") or found.get("a2"):
            begin, end = _hours(first, found.get("b") or found["b2"])
            a = replace(a, start=begin, end=end)
        if found.get("until"):
            a = replace(a, for_minutes=_until(found["until"], now))
        elif found.get("unit"):
            n = _num(found["n"]) if found.get("n") else 1
            a = replace(a, for_minutes=(n or 0) * (60 if found["unit"].lower().startswith("h") else 1))
    except ValueError:
        return Interval("say", text=_NO_WINDOW)
    if a.for_minutes is not None and not a.minutes <= a.for_minutes <= LONGEST:
        return Interval("say", text="That would be over before the first reminder." if a.for_minutes < a.minutes else "I can stop one by itself within a day at most.")
    return replace(a, weekdays="days" in found)


def when(start: int | None, end: int | None, weekdays: bool) -> str:
    """ from 9 am to 5 pm on weekdays"""
    return (f" from {clock(start)} to {clock(end)}" if start is not None and end is not None else "") + (" on weekdays" if weekdays else "")


def _ask(text: str) -> Interval | None:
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
        return Interval("say", text=_NO_WINDOW)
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
