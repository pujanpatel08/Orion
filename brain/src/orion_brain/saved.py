"""Commands kept for later: "pause the music in 20 minutes", "every weekday at 8, brief me", and routines,
"when I say movie time, close Slack and set the volume to 40". Only the owner's own words are kept. The app sends them
back as a message of theirs when they are due, so every check and card applies then as it does now."""
from __future__ import annotations

import re
from dataclasses import dataclass
from datetime import datetime, timedelta

from . import people
from .dates import MARK, When, when
from .router import Fast, _clean, route

LONGEST = 300
_LEAD_WORDS = 14
# What a command may begin with after "at 5, ...". "Tomorrow at 3 lunch with Sam" is no command.
_VERB = re.compile(r"(?:open|launch|quit|close|minimi[sz]e|hide|maximi[sz]e|play|pause|resume|unpause|stop|skip|mute|unmute|turn|set|lower|raise|lock|sleep|start|run|do|"
                   r"tell|read|give|check|show|brief|summari[sz]e|search|look|find|text|message|call|e-?mail|send|reply|click|scroll|type|put|switch|go|pull|move)\b(?! with\b)", re.I)
# These carry their own time and have their own tools.
_OWN_TIME = re.compile(r"(?:remind|(?:add|create|schedule|book)\b|(?:set|start|make|put)(?: me)? (?:an? |the |my )?(?:\w+[ -]){0,3}?(?:timer|alarm|reminder|event)\b|put .+ (?:calendar|list)$)", re.I)
_QUESTION = re.compile(r"(?:what|how)(?:'s| is| are| does)\b", re.I)
# "Tell me a joke in 5 minutes": a clear wish and a clear time. Not "tell me how to cook pasta in 20 minutes".
_PLAIN = re.compile(r"(?:tell|give|read|show) me (?!.*\b(?:how|what|when|where|why|if|whether|which|who|that|about|to|recipes?|for|from|happen\w*)\b).+", re.I)
_CLEAR_TIME = re.compile(r"\b(?:in|every|each|daily)\b", re.I)
_RUN_ROUTINE = re.compile(r"(?:run|start|do) (?:my |the )?.+ routine", re.I)
_LATER = frozenset({"open_app", "quit_app", "open_url", "close_tab", "set_volume", "media", "window", "mac_control", "run_shortcut", "look_up", "list_mail"})
_BY_THE_HOUR = re.compile(r"every (?:(?:other|half(?: an)?|\w+) )?(?:minutes?|mins?|hours?|hrs?),? (?P<rest>.+)", re.I)

_THING = r"(?:scheduled )?(?:commands?|jobs?|automations?|actions?)"
_LIST = re.compile(rf"(?:what (?:do you have|have you got|did i ask you to) (?:scheduled|schedule|planned)(?: for later)?|what are you (?:going|scheduled) to do later|"
                   rf"(?:what are |list |show(?: me)? )?(?:all )?(?:my |the |your )?(?:scheduled {_THING}|automations)|what(?:'s| is) scheduled to run)", re.I)
_CANCEL = re.compile(rf"(?:cancel|delete|remove|stop|clear|turn off) (?P<all>all )?(?:of )?(?:my |the |your |that )?(?:scheduled {_THING}|automations?)(?: (?:to|that|for) (?P<what>.+))?|"
                     r"(?:cancel|delete|remove|stop|turn off) (?:my |the |that )?(?:scheduled|daily|weekly|automatic) (?P<named>.+)|(?:stop|don't|do not) (?P<no_more>.+?) any ?more", re.I)

_NAME = r"[\"“']?(?P<name>[^\"“”,:]{2,60}?)[\"”']?"
_SAVE = [re.compile(p, re.I) for p in (
    rf"(?:when|whenever|if|any ?time) i (?:say|tell you),? {_NAME}(?:,| then\b|:)[\s,]*(?:then |you should |i want you to |please )*(?P<command>.+)",
    r"(?:when|whenever|if|any ?time) i (?:say|tell you),? [\"“](?P<name>[^\"“”]{2,60})[,.]?[\"”],? *(?:then |you should |i want you to |please )*(?P<command>.+)",
    rf"(?:make|create|save|set up|add) (?:me )?(?:a |an )?(?:new )?routine (?:called |named )?{_NAME}(?:,|:| that (?:will |should )?| to\b| which (?:will )?)[\s,]*(?P<command>.+)",
)]
_NO_COMMA = re.compile(r"(?:when|whenever|any ?time) i say (.+)", re.I)
_ROUTINES = re.compile(r"(?:what (?:are my routines|routines do i have|routines (?:are there|have i (?:made|saved|got)))|(?:list |show(?: me)? )?(?:all )?my routines)", re.I)
_FORGET = re.compile(r"(?:delete|remove|forget|cancel) (?:my |the |that )?(?:(?P<a>.+?) routine|routine (?:called |named )?(?P<b>.+))", re.I)
_TELL = re.compile(r"what(?:'s| is| does) (?:in )?(?:my |the )?(?P<name>.+?) routine(?: do)?", re.I)
# Words that answer a card or stop Orion must keep meaning that.
_KEPT = frozenset("yes yeah yep yup no nope stop cancel undo ok okay sure quiet wait help orion".split()) | {"never mind", "do it", "go ahead", "shut up", "good morning orion"}


@dataclass(frozen=True)
class Saved:
    kind: str  # "schedule", "list", "cancel", "save", "routines", "forget", "tell" or "say" (one sentence, nothing to do)
    command: str = ""
    at: datetime | None = None
    repeat: str = ""
    name: str = ""
    everything: bool = False


def _only_time(words: str, now: datetime) -> When | None:
    w = when(words.strip(" ,"), now)
    if w is None or not w.has_time or w.past or w.vague or w.minutes is not None or re.search(rf"[^\s,{MARK}]", w.rest):
        return None
    return w


def _split(t: str, now: datetime) -> tuple[When, str, bool] | None:
    """The time at one end, the command at the other, and whether the time came first."""
    words = t.split()
    for n in range(min(len(words) - 1, _LEAD_WORDS), 0, -1):
        if (w := _only_time(" ".join(words[:n]), now)) is not None:
            return w, " ".join(words[n:]).strip(" ,"), True
    for i in range(1, len(words)):
        if (w := _only_time(" ".join(words[i:]), now)) is not None:
            return w, " ".join(words[:i]).strip(" ,"), False
    return None


def _steps(fast: Fast | None) -> list[Fast]:
    out = []
    while fast is not None:
        out.append(fast)
        fast = fast.after
    return out


def _runs_later(command: str, now: datetime, is_brief) -> bool:
    """"Pause the music" at 5 is a command; "what's the weather" at 5 asks about 5 o'clock, and "text Sam I'm there at 5" ends in its own words."""
    if is_brief(command) or _RUN_ROUTINE.fullmatch(command) or ((p := people.ask(command)) and p.kind == "call"):
        return True
    steps = _steps(route(command, now))
    return bool(steps) and all((s.tool in _LATER and not s.args.get("query")) or (s.tool == "web_search" and command.lower().startswith("play ")) for s in steps)


def ask(text: str, now: datetime, is_brief=lambda s: False) -> Saved | None:
    """What `text` asks for. `now` is in the owner's time zone; `is_brief` knows the ways to ask for the briefing."""
    t = _clean(text)
    for rx in _SAVE:
        if m := rx.fullmatch(t):
            return _routine(m.group("name"), _clean(m.group("command")), now, is_brief)
    if m := _NO_COMMA.fullmatch(t):  # "when I say goodnight turn on dark mode": the name ends where a command begins
        words = m.group(1).split()
        for n in range(1, min(len(words), 6)):
            if _VERB.match(rest := " ".join(words[n:])) and route(rest, now) is not None:
                return _routine(" ".join(words[:n]), rest, now, is_brief)
    if _LIST.fullmatch(t):
        return Saved("list")
    if _ROUTINES.fullmatch(t):
        return Saved("routines")
    if m := _TELL.fullmatch(t):
        return Saved("tell", name=m.group("name"))
    if m := _FORGET.fullmatch(t):
        return Saved("forget", name=m.group("a") or m.group("b"))
    if m := _CANCEL.fullmatch(t):
        what = m.group("what") or m.group("named") or m.group("no_more") or ""
        return Saved("cancel", command=what, everything=not what and bool(m.group("all") or re.search(r"s$", t)))
    return _schedule(t, now, is_brief)


def _schedule(t: str, now: datetime, is_brief) -> Saved | None:
    if (m := _BY_THE_HOUR.fullmatch(t)) and _VERB.match(m.group("rest")) and not _OWN_TIME.match(m.group("rest")):
        return Saved("say", command="I can run a command daily, on certain days, weekly, monthly or yearly, but not by the hour yet.")
    if (got := _split(t, now)) is None:
        return None
    w, raw, first = got
    command = _clean(raw)
    if not command or len(command) > LONGEST or _OWN_TIME.match(command):
        return None
    if first:
        fits = _VERB.match(command) or is_brief(command) or (w.repeat and _QUESTION.match(command))
    else:
        fits = _runs_later(command, now, is_brief) or (_PLAIN.fullmatch(command) and len(command.split()) <= 8 and _CLEAR_TIME.search(t[len(raw):]))
    if not fits:
        return None
    at = w.start
    if is_brief(command) and at.hour >= 17 and not re.search(r"\b(?:tonight|night|evening)\b|\d ?p\.?m|\bin \w+ ", t, re.I):
        at -= timedelta(hours=12)  # a briefing "at 8" is the morning one
        while at <= now or (w.repeat == "weekdays" and at.weekday() > 4):
            at += timedelta(days=1)
    return Saved("schedule", command, at, w.repeat)


def _routine(name: str, command: str, now: datetime, is_brief) -> Saved | None:
    name = re.sub(r"\s+", " ", name).strip(" .!?'")
    if not re.search(r"\w", name) or not command:
        return None
    if plain(name) in _KEPT:
        return Saved("say", command=f"I need \"{name}\" to keep its own meaning. Pick another phrase.")
    if len(command) > LONGEST:
        return Saved("say", command="That's too long for one routine.")
    if any(rx.fullmatch(command) for rx in _SAVE) or ((inner := _schedule(command, now, is_brief)) and inner.repeat):
        return Saved("say", command="I can't put a schedule or another routine inside a routine.")
    return Saved("save", command, name=name)


def plain(name: str) -> str:
    return " ".join(re.findall(r"\w+", name.lower().replace("’", "'").replace("'", "")))


_SMALL = {"to", "the", "a", "an", "my", "me", "of", "for", "and", "that", "it", "every", "at"}


def pick(what: str, items: list[dict], key: str) -> list[dict]:
    """The items `what` means: those that hold all its words ("the scheduled briefing" is "brief me")."""
    want = {w[:5] for w in plain(what).split()} - _SMALL
    return [i for i in items if want and want <= {w[:5] for w in plain(str(i.get(key) or "")).split()}]
