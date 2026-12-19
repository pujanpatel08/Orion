"""Deterministic answers to time and date questions, so the LLM never guesses a clock."""

import difflib
import re
from datetime import datetime
from typing import Literal
from zoneinfo import ZoneInfo, available_timezones

TIME_Q = r"(?:\bwhat(?:'s|s| is)\s+the\s+time\b|\bwhat\s+time(?:'s|\s+is)\s+it\b|\bwhat\s+time\s+in\b|\b(?:current|local)\s+time\b|^\s*time\s+(?:rn|now|in)\b|\btime\s+is\s+it\b)"
DATE_Q = r"(?:\bwhat(?:'s|s| is)\s+(?:the|today'?s)\s+date\b|\bwhat\s+date\s+is\s+it\b|\bwhat\s+day\s+(?:is\s+it|is\s+today|'s\s+today|of\s+the\s+week\s+is\s+it)\b|\btoday'?s\s+date\b|\bwhat(?:'s|s| is)\s+today\b)"
PLACE = r"\bin\s+([a-z][a-z .'-]*?)\s*(?:\b(?:rn|right now|now|atm|today|tonight)\b)?\s*[?.!]*\s*$"

ALIASES = {
  **dict.fromkeys(["nyc", "ny", "new york city", "manhattan", "brooklyn", "boston", "philly", "philadelphia", "dc", "washington dc",
                   "atlanta", "miami", "orlando", "pittsburgh", "charlotte", "new jersey", "est", "edt", "eastern"], "America/New_York"),
  **dict.fromkeys(["la", "sf", "san francisco", "bay area", "silicon valley", "san jose", "cupertino", "seattle", "portland",
                   "san diego", "las vegas", "vegas", "pst", "pdt", "pacific"], "America/Los_Angeles"),
  **dict.fromkeys(["dallas", "houston", "austin", "san antonio", "minneapolis", "nashville", "new orleans", "cst", "central"], "America/Chicago"),
  **dict.fromkeys(["salt lake city", "slc", "mst", "mountain"], "America/Denver"),
  "hawaii": "Pacific/Honolulu", "alaska": "America/Anchorage", "montreal": "America/Toronto", "ottawa": "America/Toronto",
  "calgary": "America/Edmonton", "rio": "America/Sao_Paulo", "rio de janeiro": "America/Sao_Paulo",
  "cdmx": "America/Mexico_City", "guadalajara": "America/Mexico_City",
  **dict.fromkeys(["uk", "england", "manchester", "edinburgh"], "Europe/London"), "barcelona": "Europe/Madrid",
  **dict.fromkeys(["munich", "frankfurt", "hamburg"], "Europe/Berlin"), **dict.fromkeys(["milan", "florence", "venice"], "Europe/Rome"),
  "geneva": "Europe/Zurich", "kiev": "Europe/Kyiv", "st petersburg": "Europe/Moscow", "saint petersburg": "Europe/Moscow",
  **dict.fromkeys(["mumbai", "bombay", "delhi", "new delhi", "bangalore", "bengaluru", "chennai", "hyderabad", "pune",
                   "ahmedabad", "calcutta", "india"], "Asia/Kolkata"),
  "abu dhabi": "Asia/Dubai", "uae": "Asia/Dubai", "doha": "Asia/Qatar", "tel aviv": "Asia/Jerusalem", "israel": "Asia/Jerusalem",
  **dict.fromkeys(["islamabad", "lahore", "pakistan"], "Asia/Karachi"),
  **dict.fromkeys(["beijing", "shenzhen", "guangzhou", "china"], "Asia/Shanghai"), **dict.fromkeys(["osaka", "kyoto", "japan"], "Asia/Tokyo"),
  **dict.fromkeys(["korea", "south korea", "busan"], "Asia/Seoul"), **dict.fromkeys(["hanoi", "saigon", "vietnam"], "Asia/Ho_Chi_Minh"),
  "kl": "Asia/Kuala_Lumpur", "bali": "Asia/Makassar", "philippines": "Asia/Manila", "thailand": "Asia/Bangkok", "taiwan": "Asia/Taipei",
  "canberra": "Australia/Sydney", "gold coast": "Australia/Brisbane", "wellington": "Pacific/Auckland", "new zealand": "Pacific/Auckland",
  "cape town": "Africa/Johannesburg", "south africa": "Africa/Johannesburg", "egypt": "Africa/Cairo", "kenya": "Africa/Nairobi",
  "nigeria": "Africa/Lagos", "abuja": "Africa/Lagos", "utc": "UTC", "gmt": "Etc/GMT",
}
AMBIGUOUS = {"us": "the US", "usa": "the US", "america": "the US", "canada": "Canada", "australia": "Australia",
             "brazil": "Brazil", "russia": "Russia", "mexico": "Mexico", "indonesia": "Indonesia", "ist": "IST"}

WEEKDAYS = ("Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday")
MONTHS = ("January", "February", "March", "April", "May", "June", "July", "August", "September", "October",
          "November", "December")
_REGIONS = ("Africa/", "America/", "Antarctica/", "Asia/", "Atlantic/", "Australia/", "Europe/", "Indian/", "Pacific/")

_CITY_INDEX: dict[str, str] | None = None


def _city_index() -> dict[str, str]:
    global _CITY_INDEX
    if _CITY_INDEX is None:
        index: dict[str, str] = {}
        for zone in sorted(available_timezones()):
            if zone.startswith(_REGIONS):
                index.setdefault(zone.rsplit("/", 1)[-1].replace("_", " ").lower(), zone)
        _CITY_INDEX = index
    return _CITY_INDEX


def _normalize(raw: str) -> str:
    p = re.sub(r"[^a-z'\- ]", " ", raw.lower())
    p = re.sub(r"\b(?:the city of|city of|the)\b", " ", p)
    return re.sub(r"\s+", " ", p).strip()


def _zone_city(zone: str) -> str:
    return zone.rsplit("/", 1)[-1].replace("_", " ")


def resolve_place(raw: str) -> tuple[Literal["ok", "ambiguous", "unknown"], str, str]:
    p = _normalize(raw)
    if p in AMBIGUOUS:
        return "ambiguous", p, AMBIGUOUS[p]
    index = _city_index()
    key: str | None = None
    zone: str | None = None
    if p in ALIASES:
        key, zone = p, ALIASES[p]
    elif p in index:
        key, zone = p, index[p]
    else:
        keys = list(ALIASES) + [k for k in index if k not in ALIASES]
        matches = difflib.get_close_matches(p, keys, n=2, cutoff=0.8)
        if len(matches) == 1 or (matches and matches[0] == p):
            key = matches[0]
            zone = ALIASES.get(key) or index[key]
    if key is None or zone is None:
        return "unknown", p, p.title()
    label = key.title() if len(key) > 3 else _zone_city(zone)
    return "ok", zone, label


def _hm(dt: datetime) -> str:
    return f"{dt.hour % 12 or 12}:{dt.minute:02d} {'AM' if dt.hour < 12 else 'PM'}"


def _day(dt: datetime) -> str:
    return f"{WEEKDAYS[dt.weekday()]}, {MONTHS[dt.month - 1]} {dt.day}"


_PLACE_TAIL_CHARS = 120


def _place_tail(text: str) -> str:
    # PLACE backtracks cubically on long whitespace runs, and chat text can be 20,000 chars.
    # The place is anchored at the end and short, so search only a whitespace-collapsed tail.
    flat = " ".join(text.split())
    if len(flat) > _PLACE_TAIL_CHARS:
        flat = flat[-_PLACE_TAIL_CHARS:].split(" ", 1)[-1]
    return flat


def answer_clock(text: str, now: datetime) -> str | None:
    is_time = re.search(TIME_Q, text, re.I) is not None
    is_date = re.search(DATE_Q, text, re.I) is not None
    if not (is_time or is_date):
        return None
    m = re.search(PLACE, _place_tail(text), re.I)
    place = _normalize(m.group(1)) if m else ""
    if not place:
        return f"{_hm(now)}." if is_time else f"{_day(now)}."
    status, zone, label = resolve_place(place)
    if status == "ambiguous":
        if zone == "ist":
            return "Which city? IST could mean India, Israel or Ireland."
        return f"Which city in {label}? It has more than one time zone."
    if status == "unknown":
        return f"Which city is {label} near? I don't know its time zone."
    there = now.astimezone(ZoneInfo(zone))
    if there.utcoffset() == now.utcoffset():
        return f"Same as here: {_day(there)}, {_hm(there)}."
    delta = (there.date() - now.date()).days
    rel = " (tomorrow for you)" if delta == 1 else " (yesterday for you)" if delta == -1 else ""
    return f"{_day(there)}, {_hm(there)} in {label}{rel}."
