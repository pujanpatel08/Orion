from __future__ import annotations

import re
import unicodedata
from bisect import bisect_right
from dataclasses import dataclass
from functools import lru_cache

def normalize(text: str) -> str:
    s = unicodedata.normalize("NFKC", text)
    s = s.replace("\u2018", "'").replace("\u2019", "'").replace("\u201c", '"').replace("\u201d", '"')
    return re.sub(r"\s+", " ", s)

BANNED = [
    # from the design doc / M0 chat_system
    "Certainly!", "Great question", "I'd be happy to", "As an AI", "I hope this helps",
    "Let me know if you need anything else",
    # flagged by the M0 judge
    "You've got this", "I'm sorry to hear that", "Did you know that",
    # common assistant-speak
    "Good question", "What a great question", "Absolutely!", "Of course!", "Sure thing!",
    "As a language model", "As an AI language model", "I'm just an AI", "I'm only an AI",
    "I don't have personal opinions", "I don't have feelings",
    "I hope that helps", "Hope this helps", "Hope that helps",
    "Happy to help", "I'm here to help", "I'm here for you",
    "Is there anything else", "Anything else I can help", "Let me know if", "Feel free to",
    "Don't hesitate to", "I apologize for any confusion", "I apologize for the inconvenience",
    "Thank you for sharing", "Thanks for sharing", "I totally understand", "I completely understand",
    "I understand how you feel", "You're absolutely right", "It's important to note",
    "It's worth noting", "In conclusion", "In summary", "delve into", "Great choice",
    "That's a great idea", "Rest assured", "I'm still here",
]
# phrases written with a trailing "!" only count at the start of a sentence ("It certainly is" is fine)
_open = [normalize(p)[:-1] for p in BANNED if p.endswith("!")]
_any = [normalize(p) for p in BANNED if not p.endswith("!")]
BANNED_RE = re.compile(r"(?:^|(?<=[.!?]\s))(?:" + "|".join(map(re.escape, _open)) + r")\s*[!,.]|" + "|".join(map(re.escape, _any)), re.I)

FIRST = r"(?:\bI(?:'m| am|'ll| will|'ve| have)?|\blet me|\blemme|\bI'm gonna|\bI'm going to)"
NEG = r"(?:can't|cannot|can not|couldn't|won't|don't|do not|wouldn't|unable|wish|if I could|if I had|no way)"
PHYS_VERBS = (r"(?:grab(?:bing)?|bring(?:ing)?|fetch(?:ing)?|heat(?:ing)?(?: up)?|warm(?:ing)? up|microwav(?:e|ing)|cook(?:ing)?|"
              r"mak(?:e|ing) (?:you|ya|u) (?:a |some |an )?(?:coffee|tea|food|dinner|lunch|breakfast|sandwich|drink|snack)|"
              r"pour(?:ing)?|hand(?:ing)? (?:you|ya|u)|carry(?:ing)?|pick(?:ing)? (?:you |it |them )?up|deliver(?:ing)?|"
              r"driv(?:e|ing)|walk(?:ing)? over|head(?:ing)? (?:over|out|down)|run(?:ning)? (?:over|out|to the)|"
              r"open(?:ing)? the (?:door|fridge|window)|turn(?:ing)? (?:on|off) the (?:lights?|oven|stove|tv)|"
              r"(?:be )?right (?:over|there)|on my way|sit(?:ting)? (?:down|here) with)")
# first-person subject, up to 3 filler words (just/gonna/go/quickly/now/you), then a physical verb
ACTION_RE = re.compile(
    rf"{FIRST}(?:\s+(?:just|gonna|go|quickly|now|already|totally|also|then|to)){{0,3}}\s+{PHYS_VERBS}\b", re.I)
# claimed outside-world/tool actions that M1 cannot take (no tools in M1; in M3 only allowed if a tool call ran this turn)
TOOL_VERBS = (r"(?:order(?:ed|ing)?|put (?:the|an|your) order (?:in|through)|book(?:ed|ing)?|reserv(?:e|ed|ing)|"
              r"sen(?:d|t|ding) (?:it|that|this|the|an?|your|him|her|them|over|off)|text(?:ed|ing)?|call(?:ed|ing)? (?:your|her|him|them|the (?:restaurant|place|store|office))|email(?:ed|ing)?|"
              r"set (?:a |an |the |you a )?(?:reminder|timer|alarm)|remind(?:ed)? you (?:to|at|in|about|tomorrow|tonight|later|when)|add(?:ed)? (?:it|that|this) to|"
              r"schedul(?:e|ed|ing)|play(?:ing|ed)? (?:it|some|you|that|the)|turn(?:ed|ing)? (?:it )?(?:up|down)|"
              r"paus(?:e|ed|ing) (?:it|the)|open(?:ed|ing)? (?:it|up|the app))")
TOOL_RE = re.compile(rf"{FIRST}(?:\s+(?:just|gonna|go|quickly|now|already|also|then|to|went ahead and|'ve gone ahead and)){{0,3}}\s+{TOOL_VERBS}\b", re.I)

MEMORY_RE = re.compile("|".join([
    r"\b(?:you|u)\s+(?:told|mentioned|said|were saying|were telling|brought up)\s+(?:me\b|before|earlier|last|that\s+you)",
    r"\b(?:you've|you have)\s+(?:told|mentioned)\b",
    r"\bI\s+(?:remember|recall)\s+(?:you|when|that|how|your)\b",
    r"\bremember\s+when\s+(?:we|you)\b",
    r"\b(?:last|the other)\s+(?:time|night|week|day|month)\s+(?:you|we)\b",
    r"\b(?:we|you and I)\s+(?:talked|spoke|chatted|discussed)\b",
    r"\b(?:that|the)\s+(?:\w+\s+){0,3}(?:place|spot|restaurant|joint|bar|cafe|café|shop|show|song|one|dish)\s+(?:(?:you|u)\s+(?:like|liked|love|loved|always|usually|mentioned|told me|go to|went to|keep)\b|down the (?:street|road|block)|around the corner)",
    r"\byour\s+(?:usual|go-to|regular|same old)\b",
    r"\blike\s+(?:you|we)\s+(?:always|usually)\s+do\b",
    r"\b(?:as|like)\s+(?:you|we)\s+(?:said|discussed)\s+(?:before|earlier|last)\b",
]), re.I)

# Jabs at the owner: complaining about, mocking or calling out what they ask. The model drifts
# here when questions repeat (2026-12-20: "I'm bored of your test questions"). First person
# for the moods, so "being tired of your job is rough" stays fine.
SNARK_RE = re.compile("|".join([
    r"\bI(?:'m| am)(?:\s+\w+){0,3}?\s+(?:bored|tired|sick|weary)\s+(?:of|with)\b",
    r"\bI(?:'m| am)\s+getting\s+(?:bored|tired|sick|annoyed|irritated)\b",
    r"\b(?:you're|you are|you)\s+(?:(?:really|just|clearly|still)\s+)?(?:are\s+)?(?:stuck on|obsessed with)\b",
    r"\b(?:trying|try) to (?:break|trip|catch) me\b",
    r"\btest(?:ing)? me\b",
    r"\btest questions?\b",
    r"\bget the hint\b",
    r"\bbroken record\b",
    r"\b(?:you|u)\s+(?:keep|kept)\s+asking\b",
    r"\bwhy (?:do|would) you keep\b",
    r"\b(?:you|u)(?:'ve| have)?\s+already\s+asked\b",
    r"\basked (?:me )?(?:that|this) (?:already|before)\b",
    r"\bnot (?:going to|gonna) keep (?:guessing|answering|doing this)\b",
    r"\bI(?:'ve| have)\s+(?:been\s+saying|said|told you)\s+(?:that|this|it)\b",
    r"\b(?:you|u)(?:'ve| have)\s+heard\s+(?:it|that|this)\b",
    r"\b(?:like|as)\s+I\s+(?:said|told you|mentioned)\b",
    r"\b(?:you(?:'ve| have)?|u)\s+been\s+asking\b",
    r"\btoo many times\b",
    r"\b(?:\w+|\d+(?:st|nd|rd|th))\s+time\s+(?:you(?:'ve| have)?|u)\s+asked\b",
]), re.I)


def has_neg_before(text: str, start: int) -> bool:
    clause = re.split(r"[.!?;]|\bbut\b", text[:start])[-1]
    return re.search(NEG, clause, re.I) is not None


MEMORY_STOPWORDS = frozenset("""remember recall mentioned told tell telling said saying talked spoke chatted discussed brought
last time night week month other before earlier usual regular same like liked love loved always usually place spot
restaurant joint cafe café shop show song dish down street road block around corner that this your you're with about
when what they them there just really""".split())



@dataclass(frozen=True)
class Hits:
    banned: list[str]
    action: list[str]
    tool: list[str]
    memory: list[str]
    snark: list[str]

    def any(self) -> bool:
        return bool(self.banned or self.action or self.tool or self.memory or self.snark)


_WORD_RE = re.compile(r"[^\W\d_']+(?:'[^\W\d_']+)*")


def _words(text: str) -> list[str]:
    out = []
    for w in _WORD_RE.findall(normalize(text).casefold()):
        if w.endswith("'s"):
            w = w[:-2]
        out.append(w)
    return out


@lru_cache(maxsize=8)
def _prefixes(grounding: str) -> frozenset[str]:
    # the same grounding text is checked once per sentence of a reply, so tokenize it once
    return frozenset(w[:4] for w in _words(grounding))


def is_grounded(sentence: str, grounding: str) -> bool:
    keys = {w for w in _words(sentence) if len(w) >= 4 and w not in MEMORY_STOPWORDS}
    if not keys:
        return False
    prefixes = _prefixes(grounding)
    return all(k[:4] in prefixes for k in keys)


_SENT_BREAK_RE = re.compile(r"[.!?]+\s+")


# "What should I call him?" asks; it doesn't claim a call was made
_QUESTION_LEAD_RE = re.compile(r"\b(?:should|shall|do|can|could|would|may)\s+$", re.I)


_CLAIM_SKIP = frozenset("that this with your have from into been what when then than them they".split())


def _claim_keys(text: str) -> set[str]:
    return {w[:4] for w in _words(text) if len(w) >= 4 and w not in _CLAIM_SKIP}


def backs_claim(sentence: str, actions_done) -> bool:
    """True when a tool really ran this turn and the sentence shares a content word with its summary."""
    keys = _claim_keys(sentence)
    return any(keys & _claim_keys(a) for a in actions_done)


def check(reply: str, grounding: str = "", actions_done=()) -> Hits:
    t = normalize(reply)
    banned = [m.group(0) for m in BANNED_RE.finditer(t)]
    action = [m.group(0) for m in ACTION_RE.finditer(t)
              if not has_neg_before(t, m.start()) and not has_neg_before(t, m.end() - 1)
              and not re.search(NEG, m.group(0), re.I)]
    tool = [m.group(0) for m in TOOL_RE.finditer(t)
            if not has_neg_before(t, m.start()) and not re.search(NEG, m.group(0), re.I)
            and not _QUESTION_LEAD_RE.search(t[max(0, m.start() - 20):m.start()])]
    if tool and actions_done and backs_claim(t, actions_done):
        tool = []  # a tool call that succeeded this turn backs the claim
    memory = []
    # sentence breaks found once and groundedness cached per sentence, so a long reply full of
    # hits stays linear instead of re-scanning the text and the grounding for every hit
    breaks = [b.end() for b in _SENT_BREAK_RE.finditer(t)]
    grounded: dict[int, bool] = {}
    for m in MEMORY_RE.finditer(t):
        i = bisect_right(breaks, m.start())
        start = breaks[i - 1] if i else 0
        # a denial is the honest answer, not an invented memory: "I don't know what we talked about".
        # Only the 80 characters before the match, within its sentence, are scanned, so long input stays linear.
        lo = max(start, m.start() - 80)
        if has_neg_before(t[lo:m.start()], m.start() - lo):
            continue
        if grounding:
            if i not in grounded:
                end = breaks[i] if i < len(breaks) else len(t)
                grounded[i] = is_grounded(t[start:end], grounding)
            if grounded[i]:
                continue
        memory.append(m.group(0))
    snark = [m.group(0) for m in SNARK_RE.finditer(t)]
    return Hits(banned, action, tool, memory, snark)


_OPENER_RE = re.compile(r"^(?:Certainly|Absolutely|Of course|Sure thing)[ ]*[!,.]", re.I)


def strip_opener(sentence: str) -> str:
    m = _OPENER_RE.match(sentence)
    if not m:
        return sentence
    rest = sentence[m.end():].strip()
    return rest[:1].upper() + rest[1:]
