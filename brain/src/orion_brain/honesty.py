"""Catches the model saying it did something no tool did. The owner's own verb decides what counts: asked to
"minimize Chrome", a reply that says "Chrome is minimized" needs a tool that minimized something."""
from __future__ import annotations

import re

from .persona.checks import NEG

# What was asked -> what a claim of it looks like -> the summary words of an action that backs it.
_CLAIMS: tuple[tuple[str, str, str], ...] = (
    (r"minimi[sz]e", r"minimi[sz](?:ed|ing|e)", r"minimize|hide|clear"),
    (r"maximi[sz]e|full ?screen|bigger", r"maximi[sz](?:ed|ing|e)|full ?screen", r"maximize|full screen"),
    (r"hide", r"hidden|hiding|hid|hide", r"hide|minimize|clear"),
    (r"close|quit|exit|shut", r"clos(?:ed|ing|e)|quit(?:ting)?|shut", r"close|quit"),
    (r"open|launch|start|pull up|go to", r"open(?:ed|ing)?|launch(?:ed|ing)?|pull(?:ed|ing) up|loaded|running", r"open|show|run|search|play|directions"),
    (r"find|search|look|google|show", r"search(?:ed|ing)?|found|finding|find|look(?:ed|ing) (?:up|for)|pull(?:ed|ing)? up", r"search|look|show|open|play|list|check|get"),
    (r"play|put on|watch", r"play(?:ed|ing)?|put(?:ting)? on|queued", r"play|open|resume|search"),
    (r"pause|stop", r"paus(?:ed|ing|e)|stopp(?:ed|ing)", r"pause|cancel"),
    (r"send|text|message|email|call", r"sent|sending|send|text(?:ed|ing)|messag(?:ed|ing)|email(?:ed|ing)|call(?:ed|ing)", r"send|call"),
    (r"turn (?:on|off)|switch|enable|disable", r"turn(?:ed|ing) (?:on|off)|switched|enabled|disabled|(?:is|are|'s) (?:now )?(?:on|off)", r"turn|switch|mute|screen|play|pause|run"),
    (r"delete|remove|trash|clear", r"delet(?:ed|ing)|remov(?:ed|ing)|cleared|trashed", r"delete|remove|clear|undo|cancel|close"),
    (r"move|put|snap", r"mov(?:ed|ing)|snapped|plac(?:ed|ing)|put(?:ting)?|arranged", r"move|center|add|reveal"),
    (r"lock", r"lock(?:ed|ing)", r"lock"),
    (r"note|write down|save", r"noted|saved|wrote|written|writing", r"note|copy|add|remember"),
)
# "is minimized", "I've closed", "I'll search", "Minimizing it now", "Minimize it now."
_LEAD = r"(?:\b(?:is|are|was|now|been|got|'s|’s|all)\s+(?:now\s+|all\s+|already\s+)?|\bI(?:'ve|’ve|'ll|’ll|'m|’m| have| will| am)?\s+(?:just\s+|now\s+|also\s+|already\s+)?|\blet me\s+|^\s*|,\s*|\band\s+)"
_COMPILED = [(re.compile(rf"\b(?:{a})\b", re.I), re.compile(rf"{_LEAD}(?:{c})\b", re.I), re.compile(rf"\b(?:{b})", re.I)) for a, c, b in _CLAIMS]
# Statements about the owner's day or the weather, and the actions that would have had to look.
_FACTS = (
    (re.compile(r"\b(?:calendar|schedule|free time|you(?:'re| are) (?:all )?(?:free|clear|booked|busy)|nothing (?:planned|scheduled|on for)|"
                r"you(?:'ve| have) (?:got )?(?:\d+|an?|no|one|two|three) (?:\w+ )?(?:events?|meetings?|minutes|hours?))\b", re.I),
     re.compile(r"\b(?:free|busy|time|calendar|schedule|meetings?|today|tomorrow|day|week|weekend|plans?)\b", re.I), re.compile(r"calendar|event", re.I)),
    (re.compile(r"\b(?:\d+ degrees|(?:sunny|raining|rainy|cloudy|snowing) (?:today|tomorrow|outside|right now))\b", re.I),
     re.compile(r"\b(?:weather|rain|cold|hot|warm|umbrella|coat|jacket|outside|temperature|snow)\b", re.I), re.compile(r"weather", re.I)),
)
_NEG = re.compile(rf"\b(?:{NEG}|not|isn't|didn't|failed|never|nothing|no such)\b", re.I)


def unbacked(sentence: str, owner_text: str, actions_done: list[str]) -> bool:
    s = sentence.replace("’", "'")
    if s.rstrip().endswith("?"):
        return False
    for says, asked, looked in _FACTS:
        if asked.search(owner_text) and says.search(s) and not re.search(r"\b(?:can't|couldn't|haven't|didn't) (?:check|see|look|get)", s, re.I) \
                and not any(looked.search(a) for a in actions_done):
            return True
    if _NEG.search(s):
        return False
    for asked, claim, backing in _COMPILED:
        if asked.search(owner_text) and claim.search(s) and not any(backing.search(a) for a in actions_done):
            return True
    return False
