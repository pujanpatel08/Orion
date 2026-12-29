"""Which spoken sentences may be sent to an online voice (ElevenLabs). A reply stays on the Mac unless code here clears
it: the model always sees the owner's saved facts, so where a sentence came from is not enough, its words count too."""
from __future__ import annotations

import re
import unicodedata

from .privacy import _words, is_personal

# Results of these hold nothing about the owner. Every other tool makes the turn, and the rest of that conversation, private.
_PUBLIC_TOOLS = frozenset({"open_app", "quit_app", "open_url", "set_volume", "media", "set_timer", "window",
                           "web_search", "look_up", "mac_status", "mac_control", "ui_scroll", "weather"})
_PUBLIC_SITES = frozenset({"google", "youtube", "wikipedia", "spotify"})


def is_public(tool: str, args: dict) -> bool:
    """Some public tools have a private side: what is playing, where the owner is, where they are going."""
    if tool == "media":
        return args.get("action") in ("play", "pause", "next", "previous")
    if tool == "weather":
        return bool(args.get("place"))
    if tool == "web_search":
        return args.get("site") in _PUBLIC_SITES  # maps and directions say where the owner is going
    return tool in _PUBLIC_TOOLS


# The owner talking about themself or their people. Only a request that opens with "tell me" and the like, and the names
# of the Mac's own parts, say nothing about anyone. "How do I", "I want to" and "for me" can all lead into something private.
_SELF = re.compile(r"\b(?:i|i'?m|i'?ve|i'?d|i'?ll|im|ive|my|mine|myself|me|we|we'?re|we'?ve|us|our|ours)\b", re.I)
_PLAIN = re.compile(r"^\W*(?:(?:hey|hi|ok|okay|orion|please|can you|could you|will you|would you)\W+)*(?:tell|give|show|read|get|play|find|teach) me\b|"
                    r"\bmy (?:mac|macbook|computer|laptop|screen|display|battery|volume|brightness|music|speakers?)\b", re.I)
# Words too ordinary to give a saved fact away. Compared by their first letters, like the facts.
_COMMON = frozenset("""
ago all and any are but can for her him his may nor our out per she who
about above across after again against ahead almost alone along already also although always among another answer anyone anything
around asked asking away back based because become been before behind being below best better between both bring called came
cannot come comes could current day days did does doing done down during each early easy either else enough even ever every
everything exactly far feel few find fine first from full gets getting give gives goes going gone good great had half happen hard has
have having hear help here high hold home hour hours how however idea instead into its just keep kind know last late later least
less let life like likes little long look looking looks lot made make makes making many matter maybe mean means might minute minutes more
most mostly much must name near need needs never new next nice night none not nothing now off often okay once one only open orion other
others over own owner part people person place play plus point prefers pretty probably put question quite rather read ready real really
right run said same say says second see seems set several she should show side simple since small some someone something soon sort
start still stop such sure take takes talk tell than thank that the their them then there these they thing things think this those
though three through time times today together tomorrow tonight too took toward tried try trying turn two under until upon use used
user uses using usually very wait want wants was way ways week weeks well went were what when where whether which while who whole why will with
within without word words work works would year years yes yet you your yours
""".split())
_ROOT = 5  # "allergic" and "allergies" are one word here


_SMALL = {w: n for n, w in enumerate("zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen "
                                     "sixteen seventeen eighteen nineteen".split())}
_TENS = {w: n * 10 for n, w in enumerate("twenty thirty forty fifty sixty seventy eighty ninety".split(), 2)}
_BIG = frozenset({"hundred", "hundreds", "thousand", "thousands", "million", "millions", "billion", "billions", "dozen", "grand"})
# "Fourteenth" and "thirty-seventh" are 14 and 37: birthdays and streets are said that way.
_ORDINALS = {w: n for n, w in enumerate("first second third fourth fifth sixth seventh eighth ninth tenth eleventh twelfth thirteenth fourteenth "
                                        "fifteenth sixteenth seventeenth eighteenth nineteenth".split(), 1)}
_ORDINALS |= {w[:-1] + "ieth": n for w, n in _TENS.items()}
_VALUE = _SMALL | _TENS | _ORDINALS
_UNITS = [w for w, n in (_SMALL | _ORDINALS).items() if 0 < n < 10]
_NUMBER = re.compile(rf"\d+|\b(?P<tens>{'|'.join(_TENS)})[\W_]*(?P<unit>{'|'.join(_UNITS)})\b|\b(?:{'|'.join([*_VALUE, *_BIG])})\b", re.I)


def _numbers(text: str) -> tuple[set[str], bool]:
    """The small numbers in a text, and whether it holds a bigger one. There are too many ways to write 1450 ("$1,450.00",
    "fourteen fifty", "14 hundred and fifty") to compare them, so a big one is only noticed: three digits, a word like
    hundred, or two numbers side by side."""
    plain = "".join(str(unicodedata.digit(c)) if c.isdigit() else c for c in unicodedata.normalize("NFKC", text)).lower()
    small, big, end = set(), False, None
    for m in _NUMBER.finditer(plain):
        w = m.group()
        beside = end is not None and re.fullmatch(r"[\W_]*(?:and|point|oh|o)?[\W_]*", plain[end:m.start()]) is not None
        big = big or beside or w in _BIG or (w.isdigit() and len(w) > 2) or bool(re.match(r"\d+\s?[kmb]\b", plain[m.start():]))
        if m["tens"]:
            t, u = _TENS[m["tens"]], _VALUE[m["unit"]]
            small |= {str(t + u), str(t), str(u)}  # one number, or two that happen to stand together
        elif w not in ("one", "first"):  # "that one", "first, boil it"
            small.add(str(int(w)) if w.isdigit() else str(_VALUE.get(w, w)))
        end = m.end()
    return small, big


def _roots(text: str) -> set[str]:
    return {w[:_ROOT] for _, w in _words(text) if len(w) > 2 and w not in _COMMON and w not in _VALUE and w not in _BIG}


def owner_is_personal(text: str, terms: frozenset[str]) -> bool:
    """The owner's message says something about their life, so no answer to it goes out."""
    rest = _PLAIN.sub(" ", text.replace("’", "'"))
    return bool(_SELF.search(rest)) or is_personal(text, terms)


def may_leave(sentence: str, card: str, terms: frozenset[str]) -> bool:
    """No name, number or telling word in the sentence is also in the owner's saved facts."""
    if is_personal(sentence, terms) or _roots(sentence) & _roots(card):
        return False
    (small, big), (saved, saved_big) = _numbers(sentence), _numbers(card)
    return not small & saved and not (big and saved_big)
