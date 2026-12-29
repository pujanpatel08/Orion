"""Which spoken sentences may be sent to an online voice (ElevenLabs). A reply stays on the Mac unless code here clears
it: the model always sees the owner's saved facts, so where a sentence came from is not enough, its words count too."""
from __future__ import annotations

import re

from .privacy import _words, is_personal

# Results of these hold nothing about the owner. Every other tool makes the turn, and the rest of that conversation, private.
PUBLIC_TOOLS = frozenset({"open_app", "quit_app", "open_url", "set_volume", "media", "set_timer", "cancel_timer", "window",
                          "web_search", "look_up", "mac_status", "mac_control", "ui_scroll", "weather"})
# The owner talking about themself or their people. "Tell me a joke" and "turn up my music" say nothing about anyone.
_SELF = re.compile(r"\b(?:i|i'?m|i'?ve|i'?d|i'?ll|im|ive|my|mine|myself|me|we|we'?re|we'?ve|us|our|ours)\b", re.I)
_PLAIN = re.compile(r"\b(?:tell|give|show|read|get|play|find|let|teach|remind|for|to|with) me\b|\blet'?s\b|"
                    r"\bmy (?:mac|macbook|computer|laptop|screen|display|battery|volume|brightness|music|song|speakers?|apps?|windows?|timers?|desktop)\b|"
                    r"\bhow do (?:i|we)\b|\bi (?:want|need|would like|'?d like) (?:you )?to\b", re.I)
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


def _roots(text: str) -> set[str]:
    return {w[:_ROOT] for _, w in _words(text) if len(w) > 2 and w not in _COMMON} | set(re.findall(r"\d{2,}", text))


def owner_is_personal(text: str, terms: frozenset[str]) -> bool:
    """The owner's message says something about their life, so no answer to it goes out."""
    rest = _PLAIN.sub(" ", text.replace("’", "'"))
    return bool(_SELF.search(rest)) or is_personal(text, terms)


def may_leave(sentence: str, card: str, terms: frozenset[str]) -> bool:
    """No name, number or telling word in the sentence is also in the owner's saved facts."""
    return not is_personal(sentence, terms) and not _roots(sentence) & _roots(card)
