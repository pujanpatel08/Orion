"""Requests about what is in front of the owner: "summarize this page", "what does this error mean"."""
from __future__ import annotations

import re

_THING = (r"(?:(?:web ?)?page|article|e-?mail|message|document|doc|pdf|window|website|site|text|error|code|thread|post|paper|tab|"
          r"selection|paragraph|section|story|recipe|chat|conversation|assignment|question|essay|slide|contract|letter)")
_THIS = rf"(?:this(?: {_THING})?|(?:that|the) {_THING})"
_MORE = r"(?: (?:to|in|into|for|like|as|so|and|please|briefly|simply|quickly)\b.{0,80})?"
_SCREEN = re.compile(
    rf"(?:(?:what(?:'s| is|s)|read(?: me)?|tell me|look at|check|see|describe|summari[sz]e|explain)(?: what(?:'s| is|s))?(?: on)? (?:my|the|this) screen{_MORE}|"
    rf"(?:read|summari[sz]e|sum up|explain|translate|proofread|review|simplify|rewrite|describe|break down|tl;?dr|give me (?:a |the )?(?:summary|gist) of|what(?:'s| is|s) the (?:gist|point) of)(?: me)? {_THIS}{_MORE}|"
    rf"what (?:does|do) this(?: {_THING})? (?:say|mean){_MORE}|what am i (?:looking at|reading)|what(?:'s| is|s) {_THIS}(?: about| saying)?|"
    rf"(?:help me )?(?:write|draft)(?: me)? (?:a |an )?(?:reply|response|answer) to {_THIS}{_MORE})", re.I)


def about_screen(text: str) -> bool:
    return bool(_SCREEN.fullmatch(text.replace("’", "'")))
