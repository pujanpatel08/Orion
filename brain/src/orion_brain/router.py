"""T0 router: pure regex rules for instant commands. The whole utterance must be the command."""
from __future__ import annotations

import re
from dataclasses import dataclass

from .tools.summaries import _dur

_UNITS = {"second": 1, "sec": 1, "minute": 60, "min": 60, "hour": 3600, "hr": 3600}
_ONES = {w: i for i, w in enumerate(
    "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen "
    "seventeen eighteen nineteen twenty".split(), 1)}
_TENS = {"thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "ninety": 90, "hundred": 100}
_NUM = r"(\d{1,6}|" + "|".join([*_ONES, *_TENS]) + r"|a hundred|one hundred)"
_UNIT = r"(seconds?|secs?|minutes?|mins?|hours?|hrs?)"
_WAKE = re.compile(r"^(?:hey|ok|okay|hi|hello|yo)\s+orion\s*[,.!]?\s*", re.I)
_PLEASE_LEAD = re.compile(r"^please[,\s]+", re.I)
_PLEASE_TAIL = re.compile(r"[,\s]+please$", re.I)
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
    t = _PLEASE_LEAD.sub("", t, count=1)
    t = t.strip().rstrip(".!?,; ").strip()
    t = _PLEASE_TAIL.sub("", t, count=1)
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


def route(text: str) -> Fast | None:
    t = _clean(text)
    low = t.lower()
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
             "next": ("next", "Next."), "skip": ("next", "Next."), "previous": ("previous", "Previous.")}
    m = re.fullmatch(r"(pause|play|resume|next|skip|previous)(?: (?:the )?(?:music|song|track|spotify))?", low)
    if m:
        action, ok = media[m.group(1)]
        return Fast("media", {"action": action}, ok, "I couldn't do that.")
    if re.fullmatch(r"what(?:'s| is|s) playing(?: now)?", low):
        return Fast("media", {"action": "now_playing"}, "{track} by {artist}.", "I couldn't tell what's playing.")

    if low in ("cancel the timer", "cancel timer", "cancel my timer", "stop the timer"):
        return Fast("cancel_timer", {}, "Timer cancelled.", "I couldn't cancel the timer.")
    if low in ("how long is left", "how much time is left", "how long is left on the timer"):
        return Fast("list_timers", {}, "{left}", "I couldn't check the timers.")

    m = re.fullmatch(r"(open|launch|switch to|quit|close) (.+)", t, re.I)
    if m:
        verb, name = m.group(1).lower(), re.sub(r"^the\s+", "", m.group(2).strip(), flags=re.I)
        name = re.sub(r"\s+app$", "", name, flags=re.I) if " " in name else name
        words = name.split()
        if (1 <= len(words) <= 4 and not any(w.lower().strip(",") in _BAD_APP_WORDS for w in words)
                and not re.search(r"[/:.\\@,&]", name)):
            if verb == "quit" or verb == "close":
                return Fast("quit_app", {"name": name}, f"Quit {name}.", f"I couldn't quit {name}.")
            return Fast("open_app", {"name": name}, f"Opening {name}.", f"I couldn't open {name}.")
        return None

    return _timer(low)
