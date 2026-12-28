"""Texting and calling someone, by rule only: the model can neither start one nor word one.

The owner's sentence gives the name and the message. The app looks the name up in Contacts, and the card
shows the exact number and text before anything is sent."""
from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass

from .router import _LEAD, _WAKE

_NAME = r"(?P<name>[\w'’.+@-]+(?: [\w'’.-]+){0,3}?)"
_NOBODY = r"(?!(?:me|us|messages?|box|file|field|size|a|an|the|it|this|that|these|those|you|yourself|address(?:es)?)\b)"
_SAYS = r"(?:\s*[:,]\s*|\s+)(?:that says|saying|to say|and (?:say|tell (?:him|her|them))|telling (?:him|her|them)|and let (?:him|her|them) know)(?: that)?[\s:,]+"
_BODY = r"(?P<body>.+)"
_SEND = r"(?:text|message|imessage|send (?:a |an )?(?:quick )?(?:text|message|imessage) to)"
_GIVE = rf"(?:send|shoot|drop) {_NOBODY}{_NAME} (?:a |an )(?:quick )?(?:text|message|imessage)"


def _rx(p: str) -> re.Pattern:
    return re.compile(p, re.I | re.S)


_SPLIT_OUT = [_rx(rf"{_SEND} {_NOBODY}{_NAME}{_SAYS}{_BODY}"), _rx(rf"{_GIVE}{_SAYS}{_BODY}"), _rx(rf"{_SEND} {_NOBODY}{_NAME}(?: that|:) {_BODY}")]
_RUN_ON = _rx(rf"{_SEND} {_NOBODY}(?P<rest>.+)")
_NO_BODY = _rx(rf"{_GIVE}")
# "Tell Alex I'm late" is a text only when Alex is a contact.
_TELL = _rx(rf"(?:tell|let) {_NOBODY}(?!him\b|her\b|them\b){_NAME}(?: know)?(?: that)? (?P<body>(?:i|i['’]\w+|we|we['’]\w+|my|happy) .+)")
_CALL = _rx(rf"(?P<how>call|phone|ring|dial|facetime|video call) {_NOBODY}{_NAME}(?P<on> on facetime| on speaker)?")
_MAIL = r"(?:e-?mail|(?:send|write) (?:an )?e-?mail to)"
_GIVE_MAIL = rf"(?:send|write|shoot) {_NOBODY}{_NAME} an e-?mail"
_ABOUT = r"(?: about (?P<subject>.+?))?"
_EMAILS = [_rx(rf"{_MAIL} {_NOBODY}{_NAME}{_ABOUT}{_SAYS}{_BODY}"), _rx(rf"{_GIVE_MAIL}{_ABOUT}{_SAYS}{_BODY}"),
           _rx(rf"{_MAIL} {_NOBODY}{_NAME}(?: that|:) {_BODY}")]
_EMAIL_WHO = _rx(rf"(?:{_MAIL} {_NOBODY}{_NAME}|(?:send|write|shoot) {_NOBODY}(?P<name2>[\w'’.+@-]+(?: [\w'’.-]+){{0,3}}?) an e-?mail)(?: about .+)?")
_PRONOUN = {"him", "her", "them", "someone", "somebody", "everyone"}


@dataclass(frozen=True)
class Ask:
    """What the owner asked for. `rest`: name and message run together, to be split once the contact is known."""
    kind: str  # "text", "email" or "call"
    name: str
    body: str = ""
    rest: str = ""
    video: bool = False
    subject: str = ""
    soft: bool = False  # not a contact after all: leave the sentence to the rest of Orion


@dataclass(frozen=True)
class Person:
    name: str
    handle: str


def start(text: str) -> str:
    """The sentence without the wake word and "can you" in front; its end is left as said."""
    t = _WAKE.sub("", re.sub(r"\s+", " ", text).strip(), count=1).strip()
    while (cut := _LEAD.sub("", t, count=1)) != t:
        t = cut.strip()
    return t


def ask(text: str) -> Ask | None:
    t = start(text)
    for rx in _SPLIT_OUT:
        if m := rx.fullmatch(t):
            return Ask("text", _bare(m.group("name")), _tidy(m.group("body")))
    for rx in _EMAILS:
        if m := rx.fullmatch(t):
            body, about = _tidy(m.group("body")), m.groupdict().get("subject") or ""
            return Ask("email", _bare(m.group("name")), body, subject=_tidy(about) or _subject(body))
    if m := _EMAIL_WHO.fullmatch(t.rstrip(".!?")):
        return Ask("email", _bare(m.group("name") or m.group("name2")))
    if m := _TELL.fullmatch(t):
        return Ask("text", _bare(m.group("name")), _tidy(m.group("body")), soft=True)
    if m := _NO_BODY.fullmatch(t.rstrip(".!?")):
        return Ask("text", _bare(m.group("name")))
    if m := _RUN_ON.fullmatch(t):
        rest = _bare(m.group("rest"))
        return Ask("text", rest.split()[0].strip(".,!?"), rest=rest) if rest.split() else None
    if m := _CALL.fullmatch(t.rstrip(".!?")):
        how = m.group("how").lower()
        return Ask("call", _bare(m.group("name")), video=how in ("facetime", "video call") or "facetime" in (m.group("on") or "").lower())
    return None


def _bare(name: str) -> str:
    return re.sub(r"^my ", "", name.strip(), flags=re.I)


def _tidy(body: str) -> str:
    b = body.strip().strip("\"“”").strip()
    return b[:1].upper() + b[1:]


def _subject(body: str) -> str:
    """The first sentence, cut at a word."""
    first = re.split(r"(?<=[.!?])\s|\n", body)[0].rstrip(".!?, ")
    return first if len(first) <= 60 else first[:60].rsplit(" ", 1)[0]


def _tokens(s: str) -> list[str]:
    plain = "".join(c for c in unicodedata.normalize("NFKD", s) if not unicodedata.combining(c))
    return re.findall(r"\w+", re.sub(r"['’]s\b|['’]", "", plain).lower())


def choose(a: Ask, contacts: object) -> tuple[list[Person], str]:
    """The people the name can mean, and the message. One person is an answer; more means Orion has to ask."""
    if a.kind == "email" and re.fullmatch(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)+", a.name):
        return [Person(a.name, a.name)], a.body  # an address said in full
    found = [(c, [_tokens(str(c.get(k) or "")) for k in ("name", "nickname")]) for c in contacts or [] if isinstance(c, dict)]
    said = _tokens(a.name)
    # Whole words only: "Al" is not Alan.
    fits = [(c, names) for c, names in found if said and any(set(said) <= set(n) for n in names)]
    body, words = a.body, a.rest.split()
    if a.rest:
        used = 1
        for n in range(min(4, len(words)), 1, -1):  # "John Smith hey": as much of the name as was said
            lead = _tokens(" ".join(words[:n]))
            if len(lead) == n and (full := [(c, names) for c, names in fits if any(x[:n] == lead for x in names)]):
                fits, used, said = full, n, lead
                break
        body = _tidy(re.sub(r"^(?:that|saying) ", "", " ".join(words[used:]), flags=re.I))
    if len(fits) > 1 and (exact := [(c, names) for c, names in fits if said in names]):
        fits = exact
    people = {(str(c.get("name")), str((c.get("email") if a.kind == "email" else c.get("phone") or c.get("email")) or "")) for c, _ in fits}
    return [Person(n, h) for n, h in sorted(people)], body


def is_pronoun(name: str) -> bool:
    return name.lower() in _PRONOUN
