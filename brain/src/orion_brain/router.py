"""T0 router: pure regex rules for instant commands. The whole utterance must be the command."""
from __future__ import annotations

import re
from dataclasses import dataclass, replace
from datetime import datetime

from .dates import MARK, every, repeats, say, when
from .reports import day_range
from .sessions import Msg
from .tools.summaries import MAC_REPLIES, _dur, search_reply, window_reply

_UNITS = {"second": 1, "sec": 1, "minute": 60, "min": 60, "hour": 3600, "hr": 3600}
_ONES = {w: i for i, w in enumerate(
    "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen "
    "seventeen eighteen nineteen twenty".split(), 1)}
_TENS = {"thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "ninety": 90, "hundred": 100}
_NUM = r"(\d{1,6}|" + "|".join([*_ONES, *_TENS]) + r"|a hundred|one hundred)"
_UNIT = r"(seconds?|secs?|minutes?|mins?|hours?|hrs?)"
_WAKE = re.compile(r"^(?:(?:um|uh|oh|so|well|hey|ok|okay|hi|hello|yo|excuse me|there)[\s,.!]+){0,4}orion\b[\s,.!]*", re.I)
_WAKE_END = re.compile(r",\s*orion$", re.I)
_LEAD = re.compile(r"^(?:(?:i (?:want|need) you to|i'd like you to|no|please|um|uh|okay|ok|so|now|and|then|just|hey|alright|all right|actually|well|you know what|never ?mind)[,.!?\s]+|(?:can|could|would|will) you\s+)", re.I)
_STUTTER = re.compile(r"^(\w+)(?:[\s,]+\1\b)+", re.I)  # "quit quit Spotify"
_SPLIT = re.compile(r"[,.;]?\s+(?:and then|and|then)\s+|\s*[,;]\s*", re.I)
MAX_STEPS = 4
# A part that starts with its own verb is a request of its own, not one more name.
_CARRIED = re.compile(r"(?!(?:tell|say|ask|give|make|write|read|send|text|call|email|help|explain|do|let|find|check|get|set|turn|play|show|remind|sing)\b).+", re.I)
_CARRY = re.compile(r"(?:open|launch|quit|close|minimi[sz]e|hide|put|move)\b", re.I)
# "Chrome is not minimized. Minimize Chrome.": a complaint, then the command.
_COMPLAINT = re.compile(r"^[^.!?]{0,60}\b(?:not|isn't|didn't|doesn't|wasn't|hasn't|still)\b[^.!?]{0,60}[.!?]\s+(?=\w)", re.I)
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
# An address said in full: "go to github.com/apple". Only well-known endings, so a file name is not a site.
_ADDRESS = re.compile(rf"(?:open(?: up)?|go to|pull up|visit) (?:https?://)?(?P<url>(?:[a-z0-9-]+\.)+(?:com|org|net|io|dev|edu|gov|co\.uk)(?:/[\w./~%-]*)?){_WHERE}", re.I)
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
                  "thing", "things", "i", "window", "windows", "tab", "tabs", "website", "websites", "site", "page", "video", "videos",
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
    t = _COMPLAINT.sub("", t, count=1)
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
CANT_REPEAT = "I can repeat things daily, on certain days, every week or every other week, monthly or yearly. Which one?"


_TO_LIST = re.compile(r"(?:add|put)\s+(?P<rest>.+)", re.I)
_LIST = re.compile(r"\s+(?:to|on|onto|in|into) (?:my |the |our )(?:(?P<name>[\w'’&-]+(?: [\w'’&-]+){0,2}) )?list\b", re.I)
_DEFAULT_LIST = {"to-do", "todo", "to do", "reminder", "reminders", "task", "tasks"}


def wants_repeat(text: str, now: datetime) -> bool:
    """A repeating reminder or event in a rhythm Orion can't do ("every three days")."""
    t = _clean(text)
    return when(t, now) is None and repeats(t) and bool(_REMIND.fullmatch(t) or (_EVENT.fullmatch(t) and _CALENDAR.search(t)) or (_TO_LIST.fullmatch(t) and _LIST.search(t)))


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
    rest, due, rule = m.group("rest"), None, ""
    if (w := when(rest, now)) is not None:
        if w.past or w.minutes is not None or (w.vague and w.start.date() == now.date()):
            return None
        rest, due, rule = w.rest, w.start, w.repeat
    elif when(f"{rest} tomorrow", now) is None:
        return None  # there is a time in it that the rules could not read
    rest = re.sub(rf"^[\s,{MARK}]+", "", rest)
    if not _REMIND_LINK.match(rest) or (title := _title(_REMIND_LINK.sub("", rest))) is None:
        return None
    if title.lower() in ("it", "this", "that", "them"):
        return None
    args = {"title": title} | ({"due": due.isoformat()} if due else {}) | ({"repeat": rule} if rule else {})
    ok = f"Reminder set {every(rule, due)}: {title}." if rule else f"Reminder set for {say(due, now)}: {title}." if due else f"Added to your reminders: {title}."
    return Fast("create_reminder", args, ok, "I couldn't add that reminder.")


def _list_item(t: str, now: datetime) -> Fast | None:
    """"Add milk to my Errands list", with an optional day or time at either end."""
    m = _TO_LIST.fullmatch(t)
    if not m or (c := _LIST.search(m.group("rest"))) is None or not c.group("name"):
        return None
    before, tail, due, rule = m.group("rest")[:c.start()], m.group("rest")[c.end():], None, ""
    rest = before + tail
    if (w := when(rest, now)) is not None:
        if w.past or w.minutes is not None or (w.vague and w.start.date() == now.date()):
            return None
        rest, due, rule = w.rest, w.start, w.repeat
    elif tail.strip() or when(f"{rest} tomorrow", now) is None:
        return None  # "... list in Notes", or a time the rules could not read
    title = _title(re.sub(rf"^[\s,{MARK}]*(?:(?:an?|some|the)\s+)?", "", rest, flags=re.I))
    if title is None or title not in before or title.lower() in ("it", "this", "that", "them", "these", "those", "something", "item", "items"):
        return None
    name = c.group("name")
    args: dict = {"title": title} | ({"due": due.isoformat()} if due else {}) | ({"repeat": rule} if rule else {})
    if name.lower() in _DEFAULT_LIST:
        where = "reminders"
    else:
        args["list"], where = name, f"{name} list"
    ok = f"Added to your {where}{f', {every(rule, due)}' if rule else f' for {say(due, now)}' if due else ''}: {title}."
    return Fast("create_reminder", args, ok, "I couldn't add that reminder.")


def _event(t: str, now: datetime) -> Fast | None:
    m = _EVENT.fullmatch(t)
    if not m or _NOT_AN_EVENT.search(t):
        return None
    rest, cal = m.group("rest"), None
    if c := _CALENDAR.search(rest):
        cal, rest = c.group("name"), rest[:c.start()] + rest[c.end():]
    if (w := when(rest, now)) is None or w.past or w.vague or not w.has_time:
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
    if w.repeat:
        args["repeat"] = w.repeat
    when_said = every(w.repeat, w.start) if w.repeat else f"for {say(w.start, now)}"
    return Fast("create_event", args, f"Added to your calendar {when_said}: {title}.", "I couldn't add that event.")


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
    verb = ""
    for i, p in enumerate(parts):
        if (m := _CARRY.match(p)) is not None:
            verb = m.group(0)
        elif verb and _CARRIED.fullmatch(p) and len(p.split()) <= (5 if verb.lower() in ("put", "move") else 3) and _single(p, now) is None:
            p = f"{verb} {p}"  # "open YouTube and Chrome"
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


def _app(raw: str) -> str | None:
    """An app's name as said, or None when the words are not one name."""
    name = re.sub(r"^(?:the|my)\s+", "", raw.strip(), flags=re.I)
    name = re.sub(r"\s+(?:app|windows?)$", "", name, flags=re.I)
    words = name.split()
    if not 1 <= len(words) <= 4 or any(w.lower().strip(",") in _BAD_APP_WORDS for w in words) or re.search(r"[/:.\\@,&]", name):
        return None
    return name[:1].upper() + name[1:]


def _query(raw: str) -> str | None:
    """What to search for. Not when it holds a second request, or stands for something said earlier."""
    q = re.sub(r"^(?:for|about|on|of|me)\s+", "", raw.strip(" ,.?!\"'“”"), flags=re.I)
    if not q or len(q) > 100 or q.lower() in _NOT_A_QUERY:
        return None
    if any(_single(_clean(p)) for p in _SPLIT.split(q)[1:]):
        return None
    return q


def _search(site: str, raw: str, play: bool = False) -> Fast | None:
    if (q := _query(raw)) is None:
        return None
    args: dict = {"query": q, "site": site} | ({"play": True} if play else {})
    return Fast("web_search", args, search_reply(site, q, play), f"I couldn't open the search for {q}.")


_NOT_A_QUERY = {"it", "that", "this", "them", "something", "anything", "one", "a video", "video", "videos", "a song", "music", "some music",
                "the video", "the song", "that song", "that video", "again", "more", "the first one", "another one", "a game", "a movie"}
_WHERE_SITE = {"youtube": "youtube", "google": "google", "google maps": "maps", "maps": "maps", "spotify": "spotify", "amazon": "amazon",
               "wikipedia": "wikipedia", "reddit": "reddit", "github": "github"}
_ON_SITE = r"(?P<site>" + "|".join(sorted(_WHERE_SITE, key=len, reverse=True)) + r")"
_FIND = r"(?:find|search(?: up)?(?: for)?|look(?: up| for)|pull up|show|get|bring up)(?: me)?"
_PLAY = r"(?:play|put on|watch|i want to watch|let's watch)(?: me)?"
_VIDEO = r"(?:an?|some|the|any)?\s*(?:good |funny |new |latest )?(?:youtube )?(?:videos?|clips?)"
_YT_THEN = re.compile(rf"(?:open|go to|pull up) youtube(?:{_WHERE})?,? (?:and then|and|then) (?:(?P<play>{_PLAY})|{_FIND}) (?P<q>.+)", re.I)
_Q_ON_SITE = re.compile(rf"(?:(?P<play>{_PLAY})|{_FIND}) (?P<q>.+?) (?:on|in|from) (?:the )?{_ON_SITE}", re.I)
_SITE_FOR_Q = re.compile(rf"(?:search|check|look on|go on) {_ON_SITE} for (?P<q>.+)", re.I)
_A_VIDEO = re.compile(rf"(?:(?P<play>{_PLAY})|{_FIND}) {_VIDEO} (?:on|about|of|for|from|with) (?P<q>.+)", re.I)
_GOOGLE = re.compile(r"(?:google|search (?:the web|the internet|online|google) for|search for) (?P<q>.+)", re.I)
_OWN_THINGS = re.compile(r"\b(?:my|files?|folders?|documents?|pdfs?|notes?|emails?|reminders?|screenshots?|downloads?)\b", re.I)
_DIRECTIONS = re.compile(r"(?:(?:get |give |show )?(?:me )?directions to|navigate to|how do i get to|take me to) (?P<q>.+)", re.I)
_NEAR = re.compile(r"(?:find|show me|search for|where(?:'s| is) (?:the )?(?:nearest|closest)|look for)(?: me)? (?P<q>.+? (?:near me|nearby|around here))", re.I)
_PLAY_MUSIC = re.compile(r"(?:play|put on)(?: me)? (?P<q>.+)", re.I)
_NOT_MUSIC = re.compile(r"\b(?:it|that|this|these|those|next|last|previous|again|video|videos|movie|game|games|show|episode|chess|music|song|songs|track|spotify|"
                        r"youtube|netflix|recording|voicemail|message|with|now)\b", re.I)
_SHAPE = {"minimize": "minimize", "minimise": "minimize", "hide": "hide", "maximize": "maximize", "maximise": "maximize"}
_THIS = r"(?:this|it|that|the window|this window|that window|the current window|my window|this app)"
_ALL = re.compile(r"(?:(?:minimi[sz]e|hide) (?:everything|all|all (?:of )?(?:my |the )?(?:windows|apps)|every window)|"
                  r"(?:show|clear)(?: me)? (?:the |my )?(?:desktop|screen)|go to (?:the |my )?desktop)", re.I)
_WEATHER = re.compile(
    r"(?:(?:what(?:'s| is|s)|how(?:'s| is|s)|check|find|give me|tell me|show me|get) (?:the |today's |tomorrow's )?(?:weather|forecast|temperature)(?: forecast)?(?: like| looking| look like| outside| going to be| gonna be)*|"
    r"(?:the )?(?:weather|forecast|weather forecast)|"
    r"(?:is it (?:going to|gonna)|will it|is it) (?:rain|raining|snow|snowing)|(?:do|will) i need (?:an umbrella|a (?:jacket|coat))|"
    r"how (?:hot|cold|warm) (?:is it|will it be)(?: outside)?)(?P<rest>(?: .*)?)", re.I)
_WHEN_TAIL = re.compile(r"\s*\b(?:right now|now|today|tonight|tomorrow(?: (?:morning|afternoon|evening|night))?|outside|out|like|later|(?:for |on |this |next |the )*(?:week|weekend|monday|tuesday|wednesday|"
                        r"thursday|friday|saturday|sunday|morning|afternoon|evening|rest of the week))\b\s*", re.I)
_DAY_TAIL = r"(?P<rest>(?: .{1,40})?)"
_AGENDA = re.compile(rf"(?:what(?:'s| is|s)(?: happening)? on (?:my|the) (?:calendar|schedule|agenda)|what(?:'s| is|s) (?:my|the) (?:schedule|agenda)(?: like| look like)?|"
                     rf"what do i have(?: going on| scheduled| planned| on)?|do i have (?:anything|time for .+?(?= (?:today|tomorrow|tonight|on|this|next)\b)|any (?:events|meetings|plans))(?: going on| scheduled| planned| on)?|"
                     rf"what(?:'s| is|s) (?:happening|going on)(?= (?:today|tomorrow|this week))|am i (?:free|busy)|(?:check|show me|read me) my (?:calendar|schedule)){_DAY_TAIL}", re.I)
_DAY_WORD = re.compile(r"(?:for |on |this |next |the |later )*(?:today|tonight|tomorrow|day after tomorrow|week|weekend|morning|afternoon|evening|"
                       r"monday|tuesday|wednesday|thursday|friday|saturday|sunday|(?:january|february|march|april|may|june|july|august|september|october|"
                       r"november|december) \d{1,2}(?:st|nd|rd|th)?)(?: (?:morning|afternoon|evening|night))?", re.I)
_REMINDERS = re.compile(r"(?:what(?:'s| is| are|s)? (?:(?:on )?my (?:reminders|to-?do list|to-?dos|tasks)|reminders do i have)|(?:show|read|list|check)(?: me)? my (?:reminders|to-?do list|to-?dos)|"
                        r"do i have any reminders|my reminders)(?P<due> (?:for |due )?today)?", re.I)
_NEWS = re.compile(r"(?:(?:what(?:'s| is|s) (?:in )?|give me |tell me |read me |any )?(?:the )?(?:latest |top |today's )*(?:news|headlines)(?: today| this morning)?|what(?:'s| is|s) (?:happening|going on) in the world)", re.I)
_NEWS_ON = re.compile(r"(?:(?:what(?:'s| is|s) |give me |any |tell me )?(?:the )?(?:latest|news|headlines|latest news) (?:on|about|with|from)) (?P<q>.+)", re.I)
_STATUS = re.compile(r"(?:(?:how much|what(?:'s| is|s)) (?:my |the )?battery(?: life)?(?: do i have)?(?: left| at| level| percentage)?|(?:my |(?:check |tell me |read me |give me |show me )(?:my |the )?)?battery(?: level| status| life| percentage)?|"
                     r"how much (?:storage|disk space|space|free space)(?: do i have)?(?: left)?(?: on my mac)?|how(?:'s| is) (?:my|the) (?:mac|computer|laptop)(?: doing)?|"
                     r"(?:run |give me )?(?:a |the )?(?:systems?|mac) (?:check|status|report|diagnostics?))", re.I)
_NOTE = re.compile(r"(?:(?:take|make|write|create|add|leave)(?: me)?(?: down)? (?:a |this )?(?:new |quick )?note(?: down)?(?: that says| saying| that| to self| about)?|note(?: down)? that|jot (?:this |that )?down(?: that)?)[:,]? (?P<q>.+)", re.I | re.S)
_CHECK_MAIL = re.compile(r"(?:(?:do i have|have i got|got|are there|is there)(?: any)?|any|check|read(?: me)?|show me|what(?:'s| is|s)(?: in)?)(?: (?:for|my|the|new|unread|latest|recent))*"
                         r" (?:e-?mails?|inbox|mail)(?: today| for me| in my inbox)?", re.I)
_BRIGHT = {"up": 15, "down": -15}


def _mac(action: str, **extra: int) -> Fast:
    return Fast("mac_control", {"action": action, **extra}, MAC_REPLIES[action], "I couldn't do that.")


def _window(action: str, app: str = "") -> Fast:
    return Fast("window", {"action": action, "app": app}, window_reply(action, app),
                f"I couldn't {'move' if action in ('left', 'right', 'center') else 'change'} {app or 'that window'}.")


def _everyday(t: str, low: str, now: datetime | None) -> Fast | None:
    """Windows, searches, weather, the calendar, the Mac itself, notes and Shortcuts."""
    if _ALL.fullmatch(t):
        return _window("minimize_all")
    if m := re.fullmatch(rf"(minimi[sz]e|hide|maximi[sz]e) (?:(?P<this>{_THIS})|(?P<app>.+))", t, re.I):
        app = "" if m.group("this") else _app(m.group("app"))
        return None if app is None else _window(_SHAPE[m.group(1).lower()], app)
    if m := re.fullmatch(rf"(?:make|put|move|snap) (?:(?P<this>{_THIS})|(?P<app>.+?)) (?:in(?:to)? |go |on |to )?(?:the )?"
                         r"(?P<how>full ?screen|bigger|left|right|center|middle)(?: (?:half|side)(?: of (?:the|my) screen)?)?", t, re.I):
        app = "" if m.group("this") else _app(m.group("app"))
        how = m.group("how").lower().replace(" ", "")
        return None if app is None else _window({"bigger": "maximize", "middle": "center"}.get(how, how), app)
    if low in ("full screen", "fullscreen", "go full screen"):
        return _window("fullscreen")
    if m := re.fullmatch(r"(?:bring back|bring up|unminimi[sz]e|restore) (.+)", t, re.I):
        return Fast("open_app", {"name": a}, f"Here's {a}.", f"I couldn't open {a}.") if (a := _app(m.group(1))) else None

    if m := re.fullmatch(r"(?:put |place |arrange |show )?(.+?) and (.+?) (?:side by side|next to each other)", t, re.I):
        a, b = _app(m.group(1)), _app(m.group(2))
        if a and b:
            return replace(_window("left", a), after=_window("right", b))
    if m := re.fullmatch(r"(?:get|move) (.+?) out of (?:my|the) way", t, re.I):
        app = "" if re.fullmatch(_THIS, m.group(1), re.I) else _app(m.group(1))
        return None if app is None else _window("minimize", app)
    if m := re.fullmatch(r"(?:it's|it is|the screen is|the screen's|my screen is|my screen's) (?:way |a bit |a little )?too (bright|dark|dim|loud|quiet)(?: in here)?", low.replace("’", "'")):
        w = m.group(1)
        if w in ("loud", "quiet"):
            return Fast("set_volume", {"delta": -15 if w == "loud" else 15}, "Volume down." if w == "loud" else "Volume up.", "I couldn't change the volume.")
        return _mac("brightness", delta=-20 if w == "bright" else 20)
    if re.fullmatch(r"(?:put on|play)(?: me)? (?:some |a little )?(?:music|tunes)(?: for me)?(?: to (?:work|study|relax|cook|clean)(?: to| with)?| while i (?:work|study|cook|clean))?", low):
        return Fast("media", {"action": "play"}, "Playing.", "I couldn't start the music.")
    if m := re.fullmatch(r"(?:turn|switch) (on|off) (?:the |my |all the )?(?:(.+?) )?lights?(?: in (?:the |my )?(.+))?|(?:turn|switch) (?:the |my |all the )?lights? (on|off)", low):
        state, room = m.group(1) or m.group(4), m.group(2) or m.group(3) or ""
        return Fast("run_shortcut", {"name": f"{room} lights {state}".strip()}, f"Lights are {state}.",
                    f"I reach lights through your Shortcuts, and there's none called {f'{room} lights {state}'.strip().title()}. Make one and I'll run it.")

    if m := _YT_THEN.fullmatch(t):
        q = re.sub(rf"^{_VIDEO} (?:on|about|of|for|from|with) ", "", m.group("q"), flags=re.I)
        return _search("youtube", q, bool(m.group("play")))
    if m := _SITE_FOR_Q.fullmatch(t):
        return _search(_WHERE_SITE[m.group("site").lower()], m.group("q"))
    if m := _Q_ON_SITE.fullmatch(t):
        site = _WHERE_SITE[m.group("site").lower()]
        q = re.sub(rf"^{_VIDEO} (?:on|about|of|for|from|with) ", "", m.group("q"), flags=re.I)
        return _search(site, q, bool(m.group("play")) and site == "youtube")
    if m := _A_VIDEO.fullmatch(t):
        return _search("youtube", m.group("q"), bool(m.group("play")))
    if m := _DIRECTIONS.fullmatch(t):
        return _search("directions", m.group("q")) if m.group("q").lower() not in _SITES else None
    if m := _NEAR.fullmatch(t):
        return _search("maps", m.group("q"))
    if (m := _GOOGLE.fullmatch(t)) and not (low.startswith("search for") and _OWN_THINGS.search(t)) and not low.startswith("google chrome"):
        return _search("google", m.group("q"))
    if (m := _PLAY_MUSIC.fullmatch(t)) and not _NOT_MUSIC.search(m.group("q")) and len(m.group("q").split()) <= 8:
        return _search("spotify", re.sub(r"^some\s+", "", m.group("q"), flags=re.I))

    if m := _WEATHER.fullmatch(t):
        rest = re.sub(r"\s+", " ", _WHEN_TAIL.sub(" ", m.group("rest"))).strip(" ,")
        p = re.fullmatch(r"(?:in|for|at) ([\w .,'-]{2,60})", rest, re.I)
        if not rest or p:
            return Fast("weather", {"place": p.group(1).strip()} if p else {}, "", "I couldn't get the weather.")
    if now is not None and (m := _AGENDA.fullmatch(t)):
        rest = m.group("rest").strip()
        if (not rest or _DAY_WORD.fullmatch(rest)) and (r := day_range(rest, now)):
            return Fast("list_events", {"start": r[0].isoformat(), "end": r[1].isoformat()}, r[2], "I couldn't check your calendar.")
    if m := _REMINDERS.fullmatch(t):
        args = {"due_before": day_range("today", now)[1].isoformat()} if m.group("due") and now else {}
        return Fast("list_reminders", args, "", "I couldn't check your reminders.")
    if _NEWS.fullmatch(t):
        return Fast("look_up", {}, "", "I couldn't get the news.")
    if (m := _NEWS_ON.fullmatch(t)) and (q := _query(m.group("q"))):
        return Fast("look_up", {"query": q}, "", "I couldn't get the news.")
    if _STATUS.fullmatch(t):
        return Fast("mac_status", {}, "", "I couldn't check that.")

    if re.fullmatch(r"lock (?:it|up|(?:my |the )?(?:mac|computer|screen|laptop))", low):
        return _mac("lock_screen")
    if re.fullmatch(r"turn off (?:the |my )?(?:screen|display)|(?:put )?(?:the |my )?(?:screen|display) (?:off|to sleep)", low):
        return _mac("sleep_display")
    if re.fullmatch(r"good ?night|(?:i'm |i am )?(?:heading|going|off) to (?:bed|sleep)(?: now)?(?:,? (?:shut|turn) (?:things|everything) (?:down|off)(?: for the night)?)?", low.replace("’", "'")):
        return Fast("mac_control", {"action": "sleep_display"}, "Good night. Screen's off.", "Good night.")
    if re.fullmatch(r"(?:put )?(?:the |my )?(?:mac|computer|laptop) to sleep|sleep (?:the |my )?(?:mac|computer|laptop)", low):
        return _mac("sleep_mac")
    if m := re.fullmatch(r"(?:(?:turn on|switch to|enable|go to|use) )?(?:the )?(dark|light) mode(?: on)?", low):
        return _mac(f"{m.group(1)}_mode")
    if re.fullmatch(r"(?:turn off|disable) (?:the )?dark mode", low):
        return _mac("light_mode")
    if re.fullmatch(r"(?:take|grab|capture|get)(?: me)? a (?:screenshot|screen shot|screen capture)(?: of (?:this|my screen|the screen))?|screenshot(?: this)?", low):
        return _mac("screenshot")
    if m := re.fullmatch(r"(?:turn (?:the |my )?(?:screen )?brightness (up|down)|turn (up|down) (?:the |my )?(?:screen )?brightness|(?:screen )?brightness (up|down))", low):
        return _mac("brightness", delta=_BRIGHT[next(g for g in m.groups() if g)])
    if m := re.fullmatch(r"make (?:the |my )?(?:screen|display) (brighter|dimmer|darker)|dim (?:the |my )?(?:screen|display)", low):
        return _mac("brightness", delta=15 if m.group(1) == "brighter" else -15)
    if (m := re.fullmatch(rf"(?:set |turn )?(?:the |my )?(?:screen )?brightness (?:up |down )?(?:to |at )?{_NUM} ?(?:%|percent)?", low)) and (v := _num(m.group(1))) is not None and v <= 100:
        return _mac("brightness", level=v)
    if m := re.fullmatch(r"(?:turn (?:it|the volume|the music|the sound) (up|down)|turn (up|down) the (?:volume|music|sound)|(louder|quieter))(?: a (?:bit|little)| some)?", low):
        up = next(g for g in m.groups() if g) in ("up", "louder")
        return Fast("set_volume", {"delta": 10 if up else -10}, "Volume up." if up else "Volume down.", "I couldn't change the volume.")

    if m := re.fullmatch(r"(?:run|start|trigger|activate) (?:(?:the |my )?shortcut (?:called |named )?(.{1,80})|(?:the |my )?(.{1,80}?) shortcut)", t, re.I):
        name = m.group(1) or m.group(2)
        return Fast("run_shortcut", {"name": name}, f"Ran {name}.", f"I couldn't run a shortcut called {name}.")
    if (m := _NOTE.fullmatch(t)) and m.group("q").lower() not in _NOT_A_QUERY:
        return Fast("create_note", {"text": m.group("q")[0].upper() + m.group("q")[1:]}, "Noted.", "I couldn't write that note.")
    return None


def _single(t: str, now: datetime | None = None) -> Fast | None:
    low = t.lower()
    if now is not None and len(t) <= 200 and (dated := _reminder(t, now) or _list_item(t, now) or _event(t, now)) is not None:
        return dated
    if not t or len(t) > 120:
        return None

    if (x := _everyday(t, low, now)) is not None:
        return x
    if _CHECK_MAIL.fullmatch(low.replace("’", "'")):
        return Fast("list_mail", {}, "", "I couldn't check your email.")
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
    if m := _ADDRESS.fullmatch(t):
        url = m.group("url")
        return Fast("open_url", {"url": f"https://{url}"}, f"Opening {url}.", f"I couldn't open {url}.")

    m = _CLOSE_THIS_TAB.fullmatch(t)
    if m:
        return _close("", m.group("browser"))
    m = _CLOSE_TAB.fullmatch(t)
    if m and m.group("site").lower() != "new" and not _NOT_A_TAB_NAME & set(m.group("site").lower().split()):
        return _close(m.group("site"), m.group("browser"))
    m = re.fullmatch(rf"close {_SITE}{_BROWSER_END}", t, re.I)
    if m and m.group("site").lower() != "chatgpt":  # also an app
        return _close(m.group("site"), m.group("browser"))

    m = re.fullmatch(r"(open|launch|switch to|pull up|quit|close) (.+)", t, re.I)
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
