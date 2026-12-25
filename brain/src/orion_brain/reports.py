"""Spoken lines built from what the app reports: weather, calendar, reminders, headlines and the Mac itself.
Fixed wording, so a report is instant and can't be made up."""
from __future__ import annotations

import re
from datetime import datetime, timedelta

from .clock import WEEKDAYS, _hm
from .dates import find


def _t(d: datetime) -> str:
    return _hm(d).replace(":00 ", " ")


def _at(raw: object, now: datetime) -> datetime | None:
    try:
        d = datetime.fromisoformat(str(raw))
    except ValueError:
        return None
    return d.astimezone(now.tzinfo) if d.tzinfo else d.replace(tzinfo=now.tzinfo)


def _join(items: list[str]) -> str:
    return items[0] if len(items) == 1 else f"{', '.join(items[:-1])} and {items[-1]}"


def _title(raw: object, limit: int = 80) -> str:
    t = " ".join(str(raw or "Untitled").split())
    return t if len(t) <= limit else t[:limit].rsplit(" ", 1)[0]  # never half a word


def day_range(text: str, now: datetime) -> tuple[datetime, datetime, str] | None:
    """The day or week a question is about: "tomorrow", "Friday", "this week". No day named is today."""
    start = now.replace(hour=0, minute=0, second=0, microsecond=0)
    low = text.lower()
    if re.search(r"\bnext week\b", low):
        start += timedelta(days=7 - start.weekday())
        return start, start + timedelta(days=7), "next week"
    if re.search(r"\b(?:this|the) week\b", low):
        return start, start + timedelta(days=7 - start.weekday()), "this week"
    if re.search(r"\b(?:this|the) weekend\b", low):
        sat = start + timedelta(days=(5 - start.weekday()) % 7) if start.weekday() != 6 else start
        return sat, sat + timedelta(days=2 if sat.weekday() == 5 else 1), "this weekend"
    if re.search(r"\b(?:today|tonight|this (?:morning|afternoon|evening))\b", low) or not (w := find(text, now)):
        return start, start + timedelta(days=1), "today"
    if w.past:
        return None
    d = w.start.replace(hour=0, minute=0, second=0, microsecond=0)
    n = (d.date() - now.date()).days
    label = "today" if n == 0 else "tomorrow" if n == 1 else WEEKDAYS[d.weekday()] if n < 7 else f"{d:%B} {d.day}"
    return d, d + timedelta(days=1), label


def events(result: dict, label: str, now: datetime) -> str:
    items = [(s, _title(e.get("title")), _at(e.get("end"), now)) for e in result.get("events") or [] if (s := _at(e.get("start"), now))]
    on = label if label in ("today", "tomorrow") or label.startswith(("this", "next")) else f"on {label}"
    if label == "today":
        items = [i for i in items if i[2] is None or i[2] > now]  # over already
    if not items:
        return f"Nothing {'else ' if label == 'today' and result.get('events') else ''}on your calendar {on}."
    many = len({s.date() for s, *_ in items}) > 1 or label.endswith(("week", "weekend"))

    def line(s: datetime, title: str, end: datetime | None) -> str:
        day = f" {WEEKDAYS[s.weekday()]}" if many else ""
        all_day = end is not None and (s.hour, s.minute) == (0, 0) and end - s >= timedelta(hours=23)
        return f"{title}{day}" + (" all day" if all_day else f" at {_t(s)}")
    lines = [line(*i) for i in items[:5]]
    more = f", plus {len(items) - 5} more" if len(items) > 5 else ""
    n = len(items)
    return f"{'One thing' if n == 1 else f'{n} things'} {on}: {_join(lines)}{more}."


def reminders(result: dict, now: datetime, *, due_only: bool = False) -> str:
    items = [(_title(r.get("title")), _at(r["due"], now) if r.get("due") else None) for r in result.get("reminders") or []]
    if not items:
        return "No reminders due today." if due_only else "You have no open reminders."
    late = sum(1 for _, d in items if d and d < now)
    lines = [t + (f" at {_t(d)}" if d and d.date() == now.date() else f" {WEEKDAYS[d.weekday()]}" if d and 0 < (d.date() - now.date()).days < 7 else "")
             for t, d in items[:5]]
    more = f", plus {len(items) - 5} more" if len(items) > 5 else ""
    tail = f" {late} overdue." if late else ""
    n = len(items)
    return f"{n} reminder{'' if n == 1 else 's'}{' due' if due_only else ''}: {_join(lines)}{more}.{tail}"


def weather(result: dict, text: str, now: datetime) -> str:
    days = [d for d in result.get("days") or [] if isinstance(d, dict)]
    cur = result.get("now") or {}
    if not days or "temp" not in cur:
        return "I couldn't get the weather."
    where = f" in {_title(result['place'])}" if result.get("place") else ""
    low = text.lower()
    if re.search(r"\b(?:week|forecast|next few days)\b", low):
        lines = [f"{WEEKDAYS[datetime.fromisoformat(d['date']).weekday()]} {d['high']} and {d['sky']}" for d in days[1:5]]
        return f"Now {cur['temp']} degrees and {cur['sky']}{where}. {_join(lines)}."
    r = day_range(text, now)
    date = r[0].date().isoformat() if r else ""
    d = next((x for x in days if x.get("date") == date), None)
    if d is None:
        return "I can only see about a week of weather ahead."
    rain = int(d.get("rain") or 0)
    if re.search(r"\b(?:rain|umbrella|snow)\b", low):
        what = "snow" if "snow" in str(d["sky"]) else "rain"
        lead = "Yes, take one" if "umbrella" in low else "Looks like it"
        if rain >= 50:
            return f"{lead}: {rain}% chance of {what} {r[2]}{where}."
        return f"{'Maybe' if rain >= 25 else 'Probably not'}: {rain}% chance of {what} {r[2]}{where}."
    wet = f", with a {rain}% chance of rain" if rain >= 20 else ""
    if r[2] == "today":
        return f"{cur['temp']} degrees and {cur['sky']}{where}. High of {d['high']}, low of {d['low']}{wet}."
    return f"{r[2][0].upper() + r[2][1:]}{where}: {d['sky']}, high of {d['high']}, low of {d['low']}{wet}."


def headlines(result: dict, n: int = 3) -> str:
    items = [_title(h.get("title"), 160).rstrip(".") for h in (result.get("headlines") or [])[:n] if isinstance(h, dict)]
    return ". ".join(items) + "." if items else "I couldn't find any headlines."


def mac(result: dict, text: str = "") -> str:
    low, out = text.lower(), []
    pct, free = result.get("battery"), result.get("disk_free_gb")
    only_disk = bool(re.search(r"\b(?:storage|space|disk)\b", low))
    only_batt = "battery" in low
    if pct is not None and not only_disk:
        out.append(f"Battery's at {pct}%" + (" and charging" if result.get("charging") else ", plugged in" if result.get("plugged_in") else "") + ".")
    elif only_batt:
        return "This Mac has no battery."
    if free is not None and not only_batt:
        out.append(f"{free} gigabytes free on disk.")
    if not only_batt and not only_disk:
        heat = result.get("heat")
        out.append("Running hot." if heat in ("serious", "critical") else "Everything's running normally.")
    return " ".join(out) or "I couldn't check that."


def mail(res: dict) -> str:
    """"3 unread. Dana Lee: Thursday. ..." The names and subjects are other people's words, so they are only read out."""
    items = [m for m in res.get("mail") or [] if isinstance(m, dict)]
    n = int(res.get("unread") or 0)
    if not n or not items:
        return "Nothing unread among your latest emails."
    said = ". ".join(f"{m.get('from') or 'Someone'}: {str(m.get('subject') or 'no subject').strip().rstrip('.')}" for m in items[:4])
    more = f". And {n - 4} more" if n > 4 else ""
    return f"{n} unread. {said}{more}."
