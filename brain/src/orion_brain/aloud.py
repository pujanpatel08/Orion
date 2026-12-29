"""Which spoken sentences may be sent to an online voice (ElevenLabs). A reply stays on the Mac unless code here clears
it: the model always sees the owner's saved facts, so where a sentence came from is not enough, its words count too."""
from __future__ import annotations

import re
import unicodedata

from .privacy import _words, is_personal

# Results of these hold nothing about the owner. Every other tool makes the turn, and the rest of that conversation, private.
_PUBLIC_TOOLS = frozenset({"open_app", "quit_app", "open_url", "set_volume", "media", "set_timer", "window",
                           "web_search", "look_up", "mac_status", "mac_control", "ui_scroll", "weather"})


def is_public(tool: str, args: dict) -> bool:
    """Some public tools have a private side: what is playing, where the owner is, where they are going."""
    if tool == "media":
        return args.get("action") in ("play", "pause", "next", "previous")
    if tool == "weather":
        return bool(args.get("place"))
    if tool == "web_search":
        return args.get("site") != "directions"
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
_BIG = {"hundred": 100, "thousand": 1000, "million": 1_000_000}


def _numbers(text: str) -> set[str]:
    """Every number, however it is written: 1450, $1,450, 1 450, "fourteen fifty", "one thousand four hundred and fifty"."""
    plain = "".join(str(unicodedata.digit(c)) if c.isdigit() else c for c in unicodedata.normalize("NFKC", text))
    out = set(re.findall(r"\d+", plain))
    out |= set(re.findall(r"\d+", re.sub(r"(?<=\d)[^\w\n](?=\d)", "", plain)))  # grouped any way: 1,450 or 555-1234
    run: list[str] = []
    for w in [*re.findall(r"[^\W\d_]+", plain.lower()), ""]:
        if w in _SMALL or w in _TENS or w in _BIG or (w == "and" and run):
            run.append(w)
            continue
        run = run[:-1] if run and run[-1] == "and" else run
        if run and run != ["one"]:  # "that one"
            total = part = 0
            said: list[int] = []  # "fourteen fifty" as two numbers side by side
            for r in run:
                if r in _BIG:
                    part = max(part, 1) * _BIG[r]
                    if _BIG[r] >= 1000:
                        total, part = total + part, 0
                elif r != "and":
                    n = _SMALL.get(r, _TENS.get(r, 0))
                    part += n
                    if said and said[-1] % 10 == 0 and said[-1] >= 20 and 0 < n < 10:
                        said[-1] += n
                    else:
                        said.append(n)
            out |= {str(total + part), "".join(map(str, said)), *map(str, said)}
        run = []
    return {n.lstrip("0") or "0" for n in out}


def _roots(text: str) -> set[str]:
    return {w[:_ROOT] for _, w in _words(text) if len(w) > 2 and w not in _COMMON and w not in _SMALL and w not in _TENS and w not in _BIG} | _numbers(text)


def owner_is_personal(text: str, terms: frozenset[str]) -> bool:
    """The owner's message says something about their life, so no answer to it goes out."""
    rest = _PLAIN.sub(" ", text.replace("’", "'"))
    return bool(_SELF.search(rest)) or is_personal(text, terms)


def may_leave(sentence: str, card: str, terms: frozenset[str]) -> bool:
    """No name, number or telling word in the sentence is also in the owner's saved facts."""
    return not is_personal(sentence, terms) and not _roots(sentence) & _roots(card)
