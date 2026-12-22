"""T0 router: pure regex rules for instant commands. The whole utterance must be the command."""
from __future__ import annotations

import re
from dataclasses import dataclass, replace
from datetime import datetime

from .dates import MARK, find, repeats, say
from .sessions import Msg
from .tools.summaries import _dur

_UNITS = {"second": 1, "sec": 1, "minute": 60, "min": 60, "hour": 3600, "hr": 3600}
_ONES = {w: i for i, w in enumerate(
    "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen "
    "seventeen eighteen nineteen twenty".split(), 1)}
_TENS = {"thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "ninety": 90, "hundred": 100}
_NUM = r"(\d{1,6}|" + "|".join([*_ONES, *_TENS]) + r"|a hundred|one hundred)"
_UNIT = r"(seconds?|secs?|minutes?|mins?|hours?|hrs?)"
_WAKE = re.compile(r"^(?:(?:um|uh|oh|so|well|hey|ok|okay|hi|hello|yo|excuse me|there)[\s,.!]+){0,4}orion\b[\s,.!]*", re.I)
_WAKE_END = re.compile(r",\s*orion$", re.I)
_LEAD = re.compile(r"^(?:(?:i (?:want|need) you to|i'd like you to|no|please|um|uh|okay|ok|so|now|and|then|just)[,\s]+|(?:can|could|would|will) you\s+)", re.I)
_STUTTER = re.compile(r"^(\w+)(?:[\s,]+\1\b)+", re.I)  # "quit quit Spotify"
_SPLIT = re.compile(r"[,.;]?\s+(?:and then|and|then)\s+|\s*[,;]\s*", re.I)
MAX_STEPS = 4
_TAIL = re.compile(r"(?:[,\s]+please|\s+for me|\s+on (?:my|this|the) (?:mac|computer|laptop))$", re.I)
# Sites worth an instant "open YouTube". Each one passes the policy because its own name is the host's main label.
_SITES = {n.lower(): (n, u) for n, u in {
    "YouTube": "https://www.youtube.com", "Google": "https://www.google.com", "Gmail": "https://www.gmail.com",
    "GitHub": "https://github.com", "Reddit": "https://www.reddit.com", "Netflix": "https://www.netflix.com",
    "Amazon": "https://www.amazon.com", "Wikipedia": "https://www.wikipedia.org",
    "Instagram": "https://www.instagram.com", "Facebook": "https://www.facebook.com",
    "Twitter": "https://twitter.com", "LinkedIn": "https://www.linkedin.com", "ChatGPT": "https://chatgpt.com",
}.items()}
_SITE = r"(?P<site>" + "|".join(_SITES) + r")(?: website| site)?"
_BROWSER = r"(?:google )?chrome|safari|firefox|arc|brave|microsoft edge|edge"
_WHERE = rf"(?: (?:in|on) (?:a new (?:tab|window)|(?:my |the )?browser|{_BROWSER}))*"
_OPEN_SITE = re.compile(rf"(?:open(?: up)?|go to|pull up|visit) {_SITE}{_WHERE}", re.I)
_SITE_IN_NEW_TAB = re.compile(rf"(?:in|on) a new (?:tab|window),? (?:open(?: up)?|go to|pull up|visit) {_SITE}", re.I)
_GO_TO_BROWSER = re.compile(rf"go to (?P<app>{_BROWSER})", re.I)
_BROWSER_END = rf"(?: (?:in|on) (?:my |the )?(?:browser|(?P<browser>{_BROWSER})))?"
_CLOSE_TAB = re.compile(
    r"(?:close|shut|get rid of) (?:the |my |that |this )?(?P<site>[\w.'-]+(?: [\w.'-]+){0,3}?) tab(?:(?: that)? (?:you|i)(?:'ve)?(?: just)? opened)?" + _BROWSER_END, re.I)
_CLOSE_THIS_TAB = re.compile(r"(?:close|shut|get rid of) (?:the |my |that |this )?(?:current )?tab" + _BROWSER_END, re.I)
# Which tab is not a name: these are for the model.
_NOT_A_TAB_NAME = {"the", "my", "that", "this", "current", "first", "second", "third", "last", "other", "next", "previous", "newest",
                   "oldest", "every", "all", "both", "same", "one", "left", "right", "a", "an", "and", "browser"}
# Only a lead-in to a site: opening a URL makes the tab.
_NEW_TAB = re.compile(rf"open (?:up )?a new (?:tab|window)(?: (?:in|on) (?:{_BROWSER}))?", re.I)
_YES = re.compile(r"(?:yes|yeah|yep|yup|sure|ok|okay|do it|go ahead|please do)"
                  r"(?:[,\s]+(?:please|do it|go ahead|(?P<verb>quit|close|open|play|pause) (?:it|that)))?", re.I)
_OFFER = re.compile(r"(?:want me to|do you want me to|should i|shall i|would you like me to)\b[^?]*\?\s*$", re.I)
_VERB_TOOLS = {"quit": ("quit_app",), "close": ("quit_app", "close_tab"), "open": ("open_app", "open_url"),
               "play": ("media",), "pause": ("media",)}
_BAD_APP_WORDS = {"file", "files", "folder", "folders", "document", "documents", "and", "then", "my",
                  # not app names: the app's prefix match would turn "close it" into iTerm
                  "it", "this", "that", "these", "those", "them", "all", "everything",
                  "window", "windows", "tab", "tabs",
                  # follow-ups about an earlier result ("open the first one") are for the model
                  "first", "second", "third", "last", "latest", "newest", "other", "same", "one", "ones"}


@dataclass(frozen=True)
class Fast:
    tool: str
    args: dict
    reply_ok: str
    reply_fail: str
    after: Fast | None = None  # a second step, run only when the first worked


def _num(word: str) -> int | None:
    w = word.lower().strip()
    if w.isdigit():
        return int(w)
    if w in ("a hundred", "one hundred"):
        return 100
    return _ONES.get(w) or _TENS.get(w)


def _clean(text: str) -> str:
    t = text.strip()
    t = _WAKE.sub("", t, count=1)
    t = _WAKE_END.sub("", t.strip().rstrip(".!?,; ")).strip()
    t = _STUTTER.sub(r"\1", t)
    for rx in (_LEAD, _TAIL):
        while (cut := rx.sub("", t, count=1)) != t:
            t = cut.strip()
    return re.sub(r"\s+", " ", t).strip()


def _timer(t: str) -> Fast | None:
    m = re.fullmatch(rf"(?:set )?(?:a |the )?timer (?:for )?{_NUM} {_UNIT}(?: for (.{{1,60}}))?", t, re.I)
    if not m:
        m = re.fullmatch(rf"(?:set |start )?(?:a |an )?{_NUM}[ -]{_UNIT} timer(?: for (.{{1,60}}))?", t, re.I)
    if not m:
        return None
    n, unit, label = m.group(1), m.group(2).lower(), (m.group(3) or "").strip()
    v = _num(n)
    if v is None:
        return None
    key = {"secs": "sec", "mins": "min", "hrs": "hr"}.get(unit, unit.rstrip("s"))
    secs = v * _UNITS[key]
    if not 1 <= secs <= 86400:
        return None
    args: dict = {"seconds": secs}
    if label:
        args["label"] = label
    return Fast("set_timer", args, f"Timer set for {_dur(secs)}.", "I couldn't start that timer.")


def _site(name: str) -> Fast:
    label, url = _SITES[name.lower()]
    return Fast("open_url", {"url": url}, f"Opening {label}.", f"I couldn't open {label}.")


def _close(site: str, browser: str | None) -> Fast | None:
    args = {"site": _SITES.get(site.lower(), (site, ""))[0]}
    if browser:
        args["browser"] = browser.lower().removeprefix("google ")
        if args["browser"] not in ("chrome", "safari"):
            return None  # Orion can't reach tabs in the others
    label = args["site"]
    if not label:
        return Fast("close_tab", args, "Closed that tab.", "I couldn't find a tab to close.")
    return Fast("close_tab", args, f"Closed the {label} tab.", f"I couldn't find a {label} tab to close.")


_REMIND = re.compile(r"(?:remind me|(?:set|add|create|make)(?: me)? (?:a |the )?reminder|reminder)\b[\s,]*(?P<rest>.*)", re.I)
_REMIND_LINK = re.compile(r"^(?:to|about|for|that)\s+", re.I)
_EVENT = re.compile(r"(?P<verb>add|schedule|book|put|create)\s+(?P<rest>.+)", re.I)
_CALENDAR = re.compile(r"\s*\b(?:to|on|in|into) (?:my |the )?(?:(?P<name>[\w'-]+) )?calendar\b", re.I)
# "Book a flight" asks for a booking, and a timer or a list entry is not an event.
_NOT_AN_EVENT = re.compile(r"\b(?:flights?|hotels?|uber|lyft|taxi|tickets?|table|rooms?|timer|alarm|reminders?|lists?|files?|folder)\b", re.I)
ONE_TIME_ONLY = "I can't set repeating reminders or events yet, only one-time ones."


def wants_repeat(text: str) -> bool:
    t = _clean(text)
    return repeats(t) and bool(_REMIND.fullmatch(t) or (_EVENT.fullmatch(t) and _CALENDAR.search(t)))


def _title(rest: str) -> str | None:
    """What is left once the time words are out. They have to sit at one end, not in the middle."""
    t = re.sub(rf"^[\s,{MARK}]+|[\s,{MARK}]+$", "", rest)
    t = re.sub(r"\s+(?:on|at|for|by|from)$", "", t, flags=re.I)
    if not t or MARK in t or len(t) > 100 or not re.search(r"\w", t):
        return None
    if any(_single(_clean(p)) for p in _SPLIT.split(t)[1:]):
        return None  # "...call mom and open Spotify" is two requests
    return t


def _reminder(t: str, now: datetime) -> Fast | None:
    m = _REMIND.fullmatch(t)
    if not m:
        return None
    rest, due = m.group("rest"), None
    if (w := find(rest, now)) is not None:
        if w.past or w.minutes is not None or (w.vague and w.start.date() == now.date()):
            return None
        rest, due = w.rest, w.start
    elif find(f"{rest} tomorrow", now) is None:
        return None  # there is a time in it that the rules could not read
    rest = re.sub(rf"^[\s,{MARK}]+", "", rest)
    if not _REMIND_LINK.match(rest) or (title := _title(_REMIND_LINK.sub("", rest))) is None:
        return None
    if title.lower() in ("it", "this", "that", "them"):
        return None
    args = {"title": title} | ({"due": due.isoformat()} if due else {})
    ok = f"Reminder set for {say(due, now)}: {title}." if due else f"Added to your reminders: {title}."
    return Fast("create_reminder", args, ok, "I couldn't add that reminder.")


def _event(t: str, now: datetime) -> Fast | None:
    m = _EVENT.fullmatch(t)
    if not m or _NOT_AN_EVENT.search(t):
        return None
    rest, cal = m.group("rest"), None
    if c := _CALENDAR.search(rest):
        cal, rest = c.group("name"), rest[:c.start()] + rest[c.end():]
    if (w := find(rest, now)) is None or w.past or w.vague or not w.has_time:
        return None
    if w.minutes is not None and not 5 <= w.minutes <= 1440:
        return None
    rest = re.sub(rf"^(?:an?\s+)?{MARK}\s*(?=\w)", "", w.rest)  # "a 30 minute call"
    rest = re.sub(r"^(?:an?|the|my)\s+", "", rest, flags=re.I)
    rest = re.sub(r"^(?:event|appointment) (?:for|called|named) (?:the |my |an? )?", "", rest, flags=re.I)
    if (title := _title(rest)) is None or title.lower() in ("it", "this", "that", "them", "something", "event", "meeting"):
        return None
    title = title[0].upper() + title[1:]
    args: dict = {"title": title, "start": w.start.isoformat()}
    if w.minutes is not None:
        args["duration_minutes"] = w.minutes
    if cal:
        args["calendar"] = cal
    return Fast("create_event", args, f"Added to your calendar for {say(w.start, now)}: {title}.", "I couldn't add that event.")


def confirmed(text: str, history: list[Msg], now: datetime | None = None) -> tuple[Fast, str] | None:
    """"Yes" to Orion's own "want me to...?": runs the owner's earlier command, if that was an exact one.
    Returns it with the owner's original words, which the policy judges; the model's offer decides nothing."""
    m = _YES.fullmatch(_clean(text))
    if not m or re.search(r"\bno\b", text, re.I):  # "No, okay" is not a yes
        return None
    past = list(history)
    while len(past) >= 2 and past[-1].role == "assistant" and past[-2].role == "user":
        if not _OFFER.search(past[-1].content):
            return None
        asked = past[-2].content
        if _YES.fullmatch(_clean(asked)):
            past = past[:-2]
            continue
        fast = route(asked, now)
        if fast is None or (m.group("verb") and fast.tool not in _VERB_TOOLS[m.group("verb").lower()]):
            return None
        return fast, asked
    return None


def route(text: str, now: datetime | None = None) -> Fast | None:
    """The whole request as an instant command, or as up to four of them ("unpause Spotify and then open
    Chrome"). One part that is not exact sends the whole request to the model. `now`, in the owner's time
    zone, is needed for reminders and events."""
    t = _clean(text)
    if (one := _single(t, now)) is not None:
        return one
    parts = [_clean(p) for p in _SPLIT.split(t) if p.strip()]
    if not 2 <= len(parts) <= MAX_STEPS + 1:
        return None
    steps: list[Fast] = []
    for i, p in enumerate(parts):
        step = _single(p, now)
        if step is None:
            if _NEW_TAB.fullmatch(p) and i + 1 < len(parts) and (nxt := _single(parts[i + 1])) and nxt.tool == "open_url":
                continue
            return None
        steps.append(step)
    if len(steps) > MAX_STEPS:
        return None
    chain: Fast | None = None
    for step in reversed(steps):
        chain = replace(step, after=chain)
    return chain


def _single(t: str, now: datetime | None = None) -> Fast | None:
    low = t.lower()
    if now is not None and len(t) <= 200 and (dated := _reminder(t, now) or _event(t, now)) is not None:
        return dated
    if not t or len(t) > 120:
        return None

    if low in ("undo", "undo that", "undo it"):
        return Fast("undo_last", {}, "Undone: {undone}.", "I couldn't undo that.")
    if low in ("mute", "mute it", "mute the volume"):
        return Fast("set_volume", {"mute": True}, "Muted.", "I couldn't mute.")
    if low in ("unmute", "unmute it"):
        return Fast("set_volume", {"mute": False}, "Unmuted.", "I couldn't unmute.")

    m = re.fullmatch(rf"(?:set )?(?:the )?volume(?: to| at)? {_NUM} ?(?:%|percent)?", low)
    if m:
        v = _num(m.group(1))
        if v is not None and 0 <= v <= 100:
            return Fast("set_volume", {"level": v}, f"Volume {v}.", "I couldn't change the volume.")
        return None
    m = re.fullmatch(r"(?:turn )?(?:the )?volume (up|down)", low)
    if m:
        up = m.group(1) == "up"
        return Fast("set_volume", {"delta": 10 if up else -10}, "Volume up." if up else "Volume down.",
                    "I couldn't change the volume.")

    media = {"pause": ("pause", "Paused."), "play": ("play", "Playing."), "resume": ("play", "Playing."),
             "unpause": ("play", "Playing."),
             "next": ("next", "Next."), "skip": ("next", "Next."), "previous": ("previous", "Previous.")}
    m = re.fullmatch(r"(pause|play|resume|unpause|next|skip|previous)(?: (?:the |my |this )?(?:music|song|track|spotify))?(?: (?:in|on) spotify)?", low)
    if m:
        action, ok = media[m.group(1)]
        return Fast("media", {"action": action}, ok, "I couldn't do that.")
    if re.fullmatch(r"what(?:'s| is|s) playing(?: now)?", low):
        return Fast("media", {"action": "now_playing"}, "{track} by {artist}.", "I couldn't tell what's playing.")

    if low in ("cancel the timer", "cancel timer", "cancel my timer", "stop the timer"):
        return Fast("cancel_timer", {}, "Timer cancelled.", "I couldn't cancel the timer.")
    if low in ("how long is left", "how much time is left", "how long is left on the timer"):
        return Fast("list_timers", {}, "{left}", "I couldn't check the timers.")

    m = _GO_TO_BROWSER.fullmatch(t)
    if m:
        name = m.group("app")
        return Fast("open_app", {"name": name}, f"Opening {name}.", f"I couldn't open {name}.")
    m = _OPEN_SITE.fullmatch(t) or _SITE_IN_NEW_TAB.fullmatch(t)
    if m:
        return _site(m.group("site"))

    m = _CLOSE_THIS_TAB.fullmatch(t)
    if m:
        return _close("", m.group("browser"))
    m = _CLOSE_TAB.fullmatch(t)
    if m and m.group("site").lower() != "new" and not _NOT_A_TAB_NAME & set(m.group("site").lower().split()):
        return _close(m.group("site"), m.group("browser"))
    m = re.fullmatch(rf"close {_SITE}{_BROWSER_END}", t, re.I)
    if m and m.group("site").lower() != "chatgpt":  # also an app
        return _close(m.group("site"), m.group("browser"))

    m = re.fullmatch(r"(open|launch|switch to|quit|close) (.+)", t, re.I)
    if m:
        verb, name = m.group(1).lower(), re.sub(r"^the\s+", "", m.group(2).strip(), flags=re.I)
        name = re.sub(r"\s+app$", "", name, flags=re.I) if " " in name else name
        words = name.split()
        if (1 <= len(words) <= 4 and not any(w.lower().strip(",") in _BAD_APP_WORDS for w in words)
                and not re.search(r"[/:.\\@,&]", name)):
            if verb == "quit" or verb == "close":
                return Fast("quit_app", {"name": name}, f"Closed {name}.", f"I couldn't quit {name}.")
            return Fast("open_app", {"name": name}, f"Opening {name}.", f"I couldn't open {name}.")
        return None

    return _timer(low)
