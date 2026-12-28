"""One email by who sent it: "read the last email from Dana", "reply to Dana's email saying 4 works".

The owner's words pick the email and are the whole reply. The app finds it among the newest ones, and the card
shows the address the reply goes to."""
from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass

from .people import _BODY, _NAME, _SAYS, _bare, _rx, _tidy, _tokens, start

_WHO = rf"(?!(?:this|that|these|it|an?|new|unread|last|latest|check)\b){_NAME}"
_LAST = r"(?:last|latest|newest|most recent)"
_MAILS = (rf"(?:the |that |my )?(?:{_LAST} )?e-?mail (?:from|by) {_WHO}", rf"{_WHO}(?<=[\w.])(?:['’]s|['’]) (?:{_LAST} )?e-?mail", rf"(?:the |my ){_LAST} e-?mail")
_REPLY = r"(?:reply|respond|write back|answer)(?: back)? to"


def _each(*patterns: str) -> list[re.Pattern]:
    return [_rx(p.replace("MAIL", m)) for p in patterns for m in _MAILS]


_REPLIES = [*_each(rf"{_REPLY} MAIL{_SAYS}{_BODY}", rf"{_REPLY} MAIL(?: that|:) {_BODY}"), _rx(rf"e-?mail {_WHO} back{_SAYS}{_BODY}")]
_NO_BODY = [*_each(rf"{_REPLY} MAIL"), _rx(rf"e-?mail {_WHO} back")]
_ABOUT = [*_each(r"(?:summari[sz]e|sum up|explain|translate|give me (?:a |the )?(?:summary|gist) of) MAIL(?: (?:to|into|for|as) .{1,60})?",
                 r"what (?:does|did) MAIL say about .{1,80}"), _rx(rf"what (?:did|does) {_WHO} e-?mail me about")]
_READ = [*_each(r"(?:read|read me|read out) MAIL(?: to me| out loud| aloud)?", r"what (?:does|did) MAIL say", r"what(?:'s|’s| is) (?:in|on) MAIL"),
         _rx(rf"what did {_WHO} e-?mail me")]


@dataclass(frozen=True)
class MailAsk:
    kind: str  # "reply", "read" or "about"
    name: str = ""  # empty: the newest email
    body: str = ""


def ask(text: str) -> MailAsk | None:
    t = start(text)
    plain = t.rstrip(".!? ")
    for kind, patterns, said in (("reply", _REPLIES, t), ("reply", _NO_BODY, plain), ("about", _ABOUT, plain), ("read", _READ, plain)):
        for rx in patterns:
            if m := rx.fullmatch(said):
                g = m.groupdict()
                return MailAsk(kind, re.sub(r"^the ", "", _bare(g.get("name") or ""), flags=re.I), _tidy(g.get("body") or ""))
    return None


def label(m: dict) -> str:
    """Who to say it is from: their name, or the real address when the name looks like one."""
    real = str(m.get("sender") or "")
    name = "".join(c for c in unicodedata.normalize("NFKC", str(m.get("from") or "")) if unicodedata.category(c) != "Cf").strip()
    return real if not name or "@" in name else name


def pick(name: str, mail: object, *, strict: bool = False) -> tuple[dict | None, list[str]]:
    """An email with no readable sender is left out: where its reply goes proves nothing about who wrote it.
    The newest email from `name`, and every sender the name fits when that is more than one person.
    `strict`, for a reply: anyone can write under any name, so one name with two addresses is two people."""
    items = [m for m in mail or [] if isinstance(m, dict) and m.get("id") and m.get("address") and m.get("sender")] if isinstance(mail, list) else []
    if not name:
        return (items[0], []) if items else (None, [])
    if "@" in name:  # an address is matched to the real one, never to a name made to look like it
        hits = [m for m in items if name.lower() == str(m["sender"]).lower()]
        return (hits[0], []) if hits else (None, [])
    said = set(_tokens(name))
    hits = [m for m in items if said and said <= set(_tokens(str(m.get("from") or "")))]
    who = list(dict.fromkeys(label(m) for m in hits))
    if strict and len(who) == 1 and len({(str(m["sender"]).lower(), str(m["address"]).lower()) for m in hits}) > 1:
        return None, list(dict.fromkeys(f"{who[0]} at {m['sender']}" for m in hits))
    return (hits[0], []) if len(who) == 1 else (None, who)


def newest_part(text: str) -> str:
    """The email without the older ones quoted under it."""
    lines = []
    for ln in text.splitlines():
        if re.fullmatch(r"\s*(?:On .{4,200} wrote:|-+ ?(?:Original|Forwarded) Message ?-+)\s*", ln, re.I):
            break
        if not ln.lstrip().startswith(">"):
            lines.append(ln)
    return "\n".join(lines).strip() or text.strip()
