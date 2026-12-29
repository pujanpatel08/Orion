"""Dates and times in the owner's own words, worked out by code: the 9B model gets them wrong.

`find` reads one date and time from a sentence, or gives up (None) when it sees none, more than one, or
anything it does not fully understand. A wrong date is worse than no date."""
from __future__ import annotations

import re
from dataclasses import dataclass, replace
from datetime import date, datetime, time, timedelta

from .clock import MONTHS, WEEKDAYS

_WORDS = {w: i for i, w in enumerate("one two three four five six seven eight nine ten eleven twelve".split(), 1)}
_WORDS |= {"a": 1, "an": 1, "a couple of": 2, "fifteen": 15, "twenty": 20, "thirty": 30, "forty-five": 45, "forty five": 45, "ninety": 90}
_N = r"(\d{1,3}|" + "|".join(sorted(_WORDS, key=len, reverse=True)) + r")"
_MIN_HR = r"(minutes?|mins?|hours?|hrs?)"
_DAY = r"(" + "|".join(WEEKDAYS) + r")(?!['’]s)"
_MONTH = r"(" + "|".join(f"{m[:3]}(?:{m[3:]})?" if len(m) > 3 else m for m in MONTHS) + r"|sept)\.?"
_ORD = r"(\d{1,2})(?:st|nd|rd|th)"
# What may follow a bare "at 5" or "on the 3rd", so "at 3 apartments" and "the 3rd chapter" are not times.
_STOP = r"(?=\s*(?:$|[,.!?\0]|(?:to|on|for|at|in the|tomorrow|today|tonight|this|next|and|remind)\b))"
_ON = r"(?:\b(?:on|for|by|due|this coming)\s+)?"
_AT = r"(?:\b(?:at|by|around|for|@)\s+)?"
_AMPM = r"([ap])\.?\s?m\b\.?"


def _rx(p: str) -> re.Pattern:
    return re.compile(p, re.I)


_IN_HALF = _rx(r"\bin (?:(half an hour)|an hour and a half)\b")
_IN = _rx(rf"\bin {_N} {_MIN_HR}\b(?! and a half)")
_FROM_NOW = _rx(rf"\b{_N} {_MIN_HR} from now\b")
_RANGE = _rx(rf"\b(?:from |between )?(\d{{1,2}})(?::(\d\d))?\s*(?:{_AMPM})?\s*(?:to|-|–|until|and)\s*(\d{{1,2}})(?::(\d\d))?\s*{_AMPM}(?!\w)")
_FOR = _rx(rf"\bfor (?:(half an hour)|(an hour and a half)|{_N} {_MIN_HR})\b")
_LONG = _rx(rf"\b{_N}[- ](minute|min|hour|hr)(?:[- ]long)?\b(?=\s+[a-z])(?!\s+(?:before|after|from|ago|later|earlier|or|and|to|at|on|for|until)\b)")
_TIMES = [
    ("clock", _rx(rf"{_AT}\b(\d{{1,2}})(?::(\d\d))?\s*{_AMPM}(?!\w)")),
    ("clock", _rx(rf"{_AT}\b(\d{{1,2}}):(\d\d)\b()")),
    ("clock", _rx(rf"\b(?:at|by|around) (\d{{1,2}})()(?: o['’]?clock)?(){_STOP}")),
    ("word", _rx(rf"\b(?:at|by|around) ({'|'.join(w for w in _WORDS if w.isalpha() and _WORDS[w] <= 12 and w not in ('a', 'an'))})(?: o['’]?clock)?{_STOP}")),
    ("noon", _rx(rf"{_AT}\b(?:noon|midday)\b")),
    ("midnight", _rx(rf"{_AT}\bmidnight\b")),
]
# After a day or its own "in the": "game night" is not a time.
_PART = _rx(r"(?:\b(?:in the |this |at )|(?<=\0)\s)(morning|afternoon|evening|night)\b")
# What it is settles morning or evening when the owner says only "at 7".
_EVENING_THING = _rx(r"\b(?:dinner|supper|drinks|party|movies?|concert|date night|game night)\b")
_MORNING_THING = _rx(r"\b(?:breakfast|wake (?:me )?up|sunrise)\b")
_PART_HOUR = {"morning": 9, "afternoon": 14, "evening": 18, "night": 20}
_DATES = [
    ("after_tomorrow", _rx(rf"{_ON}\b(?:the )?day after tomorrow\b")),
    ("tomorrow", _rx(rf"{_ON}\btomorrow\b(?!['’]s)")),
    ("tonight", _rx(rf"{_ON}\btonight\b(?!['’]s)")),
    ("today", _rx(rf"{_ON}\b(?:later )?today\b(?!['’]s)")),
    ("in_days", _rx(rf"\bin {_N} (days?|weeks?)\b")),
    ("next_week", _rx(rf"{_ON}\bnext week\b(?!['’]s)")),
    ("this_week", _rx(rf"{_ON}\bthis week\b(?!['’]s)")),
    ("weekend", _rx(rf"{_ON}\b(?:this|the) weekend\b(?!['’]s)")),
    ("month_day", _rx(rf"(?:\b{_DAY},? )?{_ON}\b{_MONTH} (?:the )?(\d{{1,2}})(?:st|nd|rd|th)?\b(?:,? (20\d\d)\b)?(?!:)")),
    ("day_month", _rx(rf"{_ON}\b(?:the )?(\d{{1,2}})(?:st|nd|rd|th)?(?: of)? {_MONTH}(?:,? (20\d\d))?(?!\w)")),
    ("ordinal", _rx(rf"(?:\b(?:on|for|by) (?:{_DAY},? )?|\b{_DAY},? )the {_ORD}{_STOP}")),
    ("slash", _rx(rf"{_ON}\b(\d{{1,2}})/(\d{{1,2}})(?:/(20\d\d))?\b")),
    ("weekday", _rx(rf"{_ON}\b(?:(this|next) )?{_DAY}\b")),
]
# Words that mean part of the time was not understood.
_LEFT_OVER = _rx(r"\b(?:today|tonight|tomorrow|yesterday|weekend|weeks?|months?|years?|hours?|hrs?|minutes?|mins?|days?|noon|midnight"
                 r"|morning|evening|afternoon|every|each|until|till|" + "|".join(WEEKDAYS) + r")\b|\b" + _MONTH + r" \d|\d\s?[ap]\.?m\b|\d:\d\d|\bhalf past\b|\bquarter (?:to|past)\b")
_REPEAT = _rx(r"\b(?:every|each) (?:other )?(?:day|night|morning|evening|afternoon|week|weekday|weekend|month|year|hour|\d+|two|three|"
              + "|".join(WEEKDAYS) + r")\b|\bon " + "(?:" + "|".join(WEEKDAYS) + r")s\b")
_ASKS = _rx(r"\b(?:remind|reminder|add|schedule|book|put|create|set|make|plan)\b")
MARK = "\0"


@dataclass(frozen=True)
class When:
    start: datetime
    days: int              # how many days the words cover: 1, or a week or weekend
    has_date: bool
    has_time: bool
    past: bool
    vague: bool            # "next week", "this weekend"
    minutes: int | None    # how long, when said
    rest: str              # the sentence with MARK where the time words were
    repeat: str = ""       # "daily", "monday,friday", ...: then `start` is the first one


class _Unsure(Exception):
    pass


def _num(w: str) -> int:
    return int(w) if w.isdigit() else _WORDS[w.lower()]


def _mins(n: str, unit: str) -> int:
    return _num(n) * (60 if unit.lower().startswith("h") else 1)


class _Text:
    def __init__(self, s: str) -> None:
        self.s = s

    def take(self, rx: re.Pattern) -> re.Match | None:
        ms = list(rx.finditer(self.s))
        if len(ms) > 1:
            raise _Unsure
        if ms:
            self.s = self.s[:ms[0].start()] + MARK + self.s[ms[0].end():]
        return ms[0] if ms else None


def _day(y: int, m: int, d: int) -> date:
    try:
        return date(y, m, d)
    except ValueError:
        raise _Unsure from None


def _upcoming(today: date, month: int, day: int, year: str | None) -> date:
    if year:
        return _day(int(year), month, day)
    d = _day(today.year, month, day)
    return d if d >= today else _day(today.year + 1, month, day)


def _month(name: str) -> int:
    return next(i for i, m in enumerate(MONTHS, 1) if m[:3].lower() == name[:3].lower())


def _weekday(name: str) -> int:
    return [w.lower() for w in WEEKDAYS].index(name.lower())


def _resolve_date(kind: str, m: re.Match, today: date) -> tuple[date, int]:
    if kind in ("today", "tonight"):
        return today, 1
    if kind == "tomorrow":
        return today + timedelta(days=1), 1
    if kind == "after_tomorrow":
        return today + timedelta(days=2), 1
    if kind == "in_days":
        return today + timedelta(days=_num(m.group(1)) * (7 if m.group(2).lower().startswith("week") else 1)), 1
    monday = today - timedelta(days=today.weekday())
    if kind == "next_week":
        return monday + timedelta(days=7), 7
    if kind == "this_week":
        return today, 7 - today.weekday()
    if kind == "weekend":
        sat = monday + timedelta(days=5)
        return max(sat, today), 2 if today <= sat else 1
    if kind == "weekday":
        wd = _weekday(m.group(2))
        if (m.group(1) or "").lower() == "next":  # the one in the week after this one
            return monday + timedelta(days=7 + wd), 1
        ahead = (wd - today.weekday()) % 7
        if ahead == 0 and (m.group(1) or "").lower() != "this":
            ahead = 7
        return today + timedelta(days=ahead), 1
    said = None
    if kind == "month_day":
        said, d = m.group(1), _upcoming(today, _month(m.group(2)), int(m.group(3)), m.group(4))
    elif kind == "day_month":
        d = _upcoming(today, _month(m.group(2)), int(m.group(1)), m.group(3))
    elif kind == "slash":
        d = _upcoming(today, int(m.group(1)), int(m.group(2)), m.group(3)) if 1 <= int(m.group(1)) <= 12 else _day(1, 13, 1)
    else:  # "the 3rd": the next month that has one
        said, n = m.group(1) or m.group(2), int(m.group(3))
        if not 1 <= n <= 31:
            raise _Unsure
        y, mo = today.year, today.month
        while True:
            try:
                d = date(y, mo, n)
                if d >= today:
                    break
            except ValueError:
                pass
            y, mo = (y, mo + 1) if mo < 12 else (y + 1, 1)
    if said and _weekday(said) != d.weekday():
        raise _Unsure  # "Tuesday the 3rd" that is not a Tuesday
    return d, 1


def _hour(h: int, minute: int, ampm: str | None, part: str | None) -> tuple[time, bool]:
    """The time, and whether morning or evening was a guess."""
    if minute > 59 or h > 23 or (ampm and not 1 <= h <= 12):
        raise _Unsure
    if ampm:
        return time(h % 12 + (12 if ampm.lower() == "p" else 0), minute), False
    if h > 12 or h == 0:
        return time(h, minute), False
    if part == "morning":
        if h == 12:
            raise _Unsure
        return time(h, minute), False
    if part:
        if part == "night" and (h < 5 or h == 12):
            raise _Unsure
        return time(h % 12 + 12, minute), False
    return time(h if 7 <= h <= 12 else h + 12, minute), True


def find(text: str, now: datetime) -> When | None:
    """`now` must carry the owner's time zone."""
    try:
        return _find(text, now)
    except _Unsure:
        return None


def _find(text: str, now: datetime) -> When | None:
    if _REPEAT.search(text):
        return None
    t = _Text(text)
    today, minutes, exact = now.date(), None, None
    if m := t.take(_IN_HALF):
        exact = 30 if m.group(1) else 90
    for rx in (_IN, _FROM_NOW):
        if m := t.take(rx):
            if exact is not None:
                raise _Unsure
            exact = _mins(m.group(1), m.group(2))
    span = t.take(_RANGE)
    if m := t.take(_FOR):
        minutes = 30 if m.group(1) else 90 if m.group(2) else _mins(m.group(3), m.group(4))
    if m := t.take(_LONG):
        if minutes is not None:
            raise _Unsure
        minutes = _mins(m.group(1), m.group(2))
    kind = day = clock = None
    days, guessed = 1, False
    for k, rx in _DATES:
        if m := t.take(rx):
            if day is not None:
                raise _Unsure
            kind, (day, days) = k, _resolve_date(k, m, today)
    said: tuple[str, re.Match] | None = None
    for k, rx in _TIMES:
        if m := t.take(rx):
            if said or span:
                raise _Unsure
            said = k, m
    part = "night" if kind == "tonight" else None
    if m := t.take(_PART):
        if part:
            raise _Unsure
        part = m.group(1).lower()
        if m.group(0).lower().startswith("this ") and day is None:
            kind, day = "today", today
    if _LEFT_OVER.search(t.s):
        raise _Unsure

    if exact is not None:
        if day or said or span or part:
            raise _Unsure
        start = datetime.fromtimestamp(now.timestamp() + exact * 60, now.tzinfo).replace(microsecond=0)
        return When(start, 1, True, True, False, False, minutes, t.s)
    if span:
        a, am, ap, b, bm, bp = span.groups()
        end, _ = _hour(int(b), int(bm or 0), bp, None)
        clock, _ = _hour(int(a), int(am or 0), ap or bp, None)
        if not ap and clock >= end:  # "11 to 1pm"
            clock, _ = _hour(int(a), int(am or 0), "a", None)
        if clock >= end or minutes is not None:
            raise _Unsure
        minutes = (end.hour - clock.hour) * 60 + end.minute - clock.minute
    elif said:
        k, m = said
        if k == "noon":
            clock = time(12)
        elif k == "midnight":
            if kind not in (None, "tonight"):
                raise _Unsure  # midnight at which end of the day?
            clock, day, kind = time(0), today + timedelta(days=1), "midnight"
        else:
            h = int(m.group(1)) if k == "clock" else _WORDS[m.group(1).lower()]
            minute, ap = (int(m.group(2) or 0), m.group(3) or None) if k == "clock" else (0, None)
            hint = part
            if part is None and 4 <= h <= 11:
                hint = "evening" if _EVENING_THING.search(text) else "morning" if _MORNING_THING.search(text) else None
            clock, guessed = _hour(h, minute, ap, hint)
    if day is None and clock is None and part is None:
        return None
    has_date, has_time = day is not None, clock is not None or part is not None
    if clock is None:
        clock = time(_PART_HOUR[part]) if part else time(9)
    vague = kind in ("next_week", "this_week", "weekend")
    start = datetime.combine(day or today, clock, now.tzinfo)
    if start <= now and guessed and (day or today) == today:
        other = start.replace(hour=(start.hour + 12) % 24)  # "at 7" said at 3 pm is 7 pm
        if other > now:
            start = other
    if start <= now and not has_date:
        start = datetime.combine(today + timedelta(days=1), clock, now.tzinfo)
    return When(start, days, has_date, has_time, start <= now, vague, minutes, t.s)


def repeats(text: str) -> bool:
    return bool(_REPEAT.search(text)) or any(rx.search(text) for _, rx in _RULES)


_DAYS = "|".join(WEEKDAYS)
_AND = r"(?:,? and |, )"
_EVERY = r"\b(?:every|each) (?:single )?"
_PART_OF = r"(?: (morning|afternoon|evening|night))?"
_RULES = [
    ("biweekly", _rx(rf"\b(?:every|each) (?:other|second|two) (?:weeks?|({_DAYS}))\b")),
    ("days", _rx(rf"(?:{_EVERY}(?=(?:{_DAYS}))|\bon (?=(?:{_DAYS})s\b))((?:{_DAYS})s?(?:{_AND}(?:every |on )?(?:{_DAYS})s?)*)\b{_PART_OF}(?!['’]s)")),
    ("weekdays", _rx(rf"(?:{_EVERY}weekday|\bon weekdays|\bweekdays(?= at\b)){_PART_OF}\b")),
    ("weekends", _rx(rf"(?:{_EVERY}weekend|\bon weekends){_PART_OF}\b")),
    ("daily", _rx(rf"{_EVERY}(?:day\b(?: in the(?= [mae])| at(?= night))?{_PART_OF}|(morning|afternoon|evening|night))\b|\b(?:every ?day|daily)\b(?=\s*(?:$|[,.]|(?:at|in|to)\b))")),
    ("weekly", _rx(rf"{_EVERY}week\b|\bweekly\b(?=\s*(?:$|[,.]|(?:at|on|to)\b))")),
    ("monthly", _rx(rf"(?: of)? {_EVERY.removeprefix(chr(92) + 'b')}month\b|\bmonthly\b(?=\s*(?:$|[,.]|(?:at|on|to)\b))")),
    ("yearly", _rx(rf"{_EVERY}year\b|\b(?:yearly|annually)\b")),
]


def _recurring(text: str, now: datetime) -> When | None:
    """"every weekday at 8": the rule, and the first time it is due."""
    hits = [(k, m) for k, rx in _RULES for m in rx.finditer(text)]
    if len(hits) != 1:
        return None
    rule, m = hits[0]
    part = next((g.lower() for g in m.groups() if g and g.lower() in _PART_HOUR), None)
    wanted: set[int] = set()
    if rule == "days":
        named = [d.lower() for d in re.findall(_DAYS, m.group(1), re.I)]
        wanted = {_weekday(d) for d in named}
        rule = ",".join(WEEKDAYS[i].lower() for i in sorted(wanted))
    elif rule in ("weekdays", "weekends"):
        wanted = set(range(5)) if rule == "weekdays" else {5, 6}
    elif rule == "biweekly" and m.group(1):
        wanted = {_weekday(m.group(1))}
    hint = "" if not part else " at night" if part == "night" else f" in the {part}"
    s = f"{text[:m.start()]}{MARK}{hint}{text[m.end():]}"
    # Asked as if at midnight, so "at 7" does not depend on when it was said.
    w = find(s, now.replace(hour=0, minute=0, second=0, microsecond=0) - timedelta(seconds=1))
    if w is None:
        if find(f"{s} tomorrow", now) is None:
            return None  # a time the rules could not read
        w = When(now, 1, False, False, False, False, None, s)
    if w.vague or (wanted and w.has_date) or re.search(r"\b(?:at|by|around) \d", w.rest):
        return None
    clock = w.start.time() if w.has_time else time(9)
    first = datetime.combine(w.start.date() if w.has_date else now.date(), clock, now.tzinfo)
    if w.has_date and first <= now:
        return None
    while first <= now or (wanted and first.weekday() not in wanted):
        first = datetime.combine(first.date() + timedelta(days=1), clock, now.tzinfo)
    return replace(w, start=first, has_date=True, has_time=True, past=False, repeat=rule)


def when(text: str, now: datetime) -> When | None:
    """One time, or a repeating one. None when the words are not fully understood."""
    try:
        return _recurring(text, now) if repeats(text) else find(text, now)
    except _Unsure:
        return None


def every(rule: str, first: datetime) -> str:
    """"every weekday at 8 AM"."""
    clock = f"{first.hour % 12 or 12}" + (f":{first.minute:02d}" if first.minute else "") + (" AM" if first.hour < 12 else " PM")
    day = WEEKDAYS[first.weekday()]
    n = first.day
    nth = f"{n}{'th' if 10 <= n % 100 <= 20 else {1: 'st', 2: 'nd', 3: 'rd'}.get(n % 10, 'th')}"
    what = {"daily": "every day", "weekdays": "every weekday", "weekends": "every Saturday and Sunday", "weekly": f"every {day}",
            "biweekly": f"every other {day}", "monthly": f"on the {nth} of every month", "yearly": f"every {MONTHS[first.month - 1]} {n}"}.get(rule)
    if what is None:
        names = [d.capitalize() for d in rule.split(",")]
        what = "every " + (names[0] if len(names) == 1 else ", ".join(names[:-1]) + " and " + names[-1])
    return f"{what} at {clock}"


def say(d: datetime, now: datetime) -> str:
    """"tomorrow at 8 AM", "Tuesday, January 5 at 10:30 AM"."""
    d = d.astimezone(now.tzinfo)
    gap = (d.date() - now.date()).days
    day = "today" if gap == 0 else "tomorrow" if gap == 1 else f"{WEEKDAYS[d.weekday()]}, {MONTHS[d.month - 1]} {d.day}"
    if gap > 300:
        day += f", {d.year}"
    clock = f"{d.hour % 12 or 12}" + (f":{d.minute:02d}" if d.minute else "") + (" AM" if d.hour < 12 else " PM")
    return f"{day} at {clock}"


def _model_time(raw: object, now: datetime) -> datetime | None:
    try:
        d = datetime.fromisoformat(raw) if isinstance(raw, str) else None
    except ValueError:
        return None
    return None if d is None else d.replace(tzinfo=now.tzinfo) if d.tzinfo is None else d.astimezone(now.tzinfo)


def fix(tool: str, args: dict, text: str, now: datetime) -> dict:
    """The model's arguments with its dates replaced by the ones in the owner's words, when those are clear."""
    if tool in ("create_reminder", "create_event"):
        args = {k: v for k, v in args.items() if k != "repeat"}  # only the owner's words make something repeat
        if (name := args.get("list")) and not re.search(
                rf"\b(?:to|on|onto|in|into) (?:my |the |our )?{re.escape(str(name))}\b|\b{re.escape(str(name))} list\b", text, re.I):
            args = {k: v for k, v in args.items() if k != "list"}  # a list nobody named ("Sundays")
        if (r := when(text, now)) is not None and r.repeat:
            out = {**args, "due" if tool == "create_reminder" else "start": r.start.isoformat(), "repeat": r.repeat}
            if tool == "create_event":
                out["end"] = None
                if r.minutes and 5 <= r.minutes <= 1440:
                    out["duration_minutes"] = r.minutes
            return out
    if tool not in ("create_reminder", "create_event", "list_events", "list_reminders") or (w := find(text, now)) is None:
        return args
    if tool.startswith("list_"):
        if not w.has_date:
            return args
        first = w.start.replace(hour=0, minute=0, second=0)
        end = datetime.combine(first.date() + timedelta(days=w.days), time(0), now.tzinfo).isoformat()
        return {**args, "start": first.isoformat(), "end": end} if tool == "list_events" else {**args, "due_before": end}
    if w.past or w.vague:
        return args
    key = "due" if tool == "create_reminder" else "start"
    model = _model_time(args.get(key), now)
    start = w.start
    if not w.has_time and model is not None and tool == "create_event":
        start = datetime.combine(w.start.date(), model.time(), now.tzinfo)
    elif not w.has_date and model is not None and not _ASKS.search(text):
        # Only an answer ("noon") to Orion's question: the day came from what was said before.
        same = datetime.combine(model.date(), w.start.time(), now.tzinfo)
        start = same if same > now else start
    out = {**args, key: start.isoformat()}
    if tool == "create_event" and w.minutes and 5 <= w.minutes <= 1440:
        out["duration_minutes"], out["end"] = w.minutes, None
    elif tool == "create_event" and (end := _model_time(args.get("end"), now)) and model:
        length = end - model
        out["end"] = (start + length).isoformat() if timedelta(0) < length <= timedelta(days=1) else None
    return out
