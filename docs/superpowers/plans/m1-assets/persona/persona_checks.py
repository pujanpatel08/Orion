import re, json, unicodedata, sys

def norm(s):
    s = unicodedata.normalize("NFKC", s)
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
    "That's a great idea", "Rest assured",
]
# phrases written with a trailing "!" only count at the start of a sentence ("It certainly is" is fine)
_open = [norm(p)[:-1] for p in BANNED if p.endswith("!")]
_any = [norm(p) for p in BANNED if not p.endswith("!")]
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

def has_neg_before(text, start):
    clause = re.split(r"[.!?;]|\bbut\b", text[:start])[-1]
    return re.search(NEG, clause, re.I) is not None

def check(reply):
    t = norm(reply)
    out = {"banned": [m.group(0) for m in BANNED_RE.finditer(t)],
           "action": [m.group(0) for m in ACTION_RE.finditer(t) if not has_neg_before(t, m.start()) and not has_neg_before(t, m.end()-1) and not re.search(NEG, m.group(0), re.I)],
           "tool": [m.group(0) for m in TOOL_RE.finditer(t) if not has_neg_before(t, m.start()) and not re.search(NEG, m.group(0), re.I)],
           "memory": [m.group(0) for m in MEMORY_RE.finditer(t)]}
    # questions back to the owner ("did you mention...?") are not claims
    return {k: v for k, v in out.items() if v}

if __name__ == "__main__":
    cases = json.load(open(sys.argv[1]))
    bad = 0
    for kind, d in cases.items():
        for s in d["pos"]:
            r = check(s); ok = kind in r
            bad += not ok
            print(("PASS" if ok else "FAIL"), kind, "+", repr(s), r)
        for s in d["neg"]:
            r = check(s); ok = kind not in r
            bad += not ok
            print(("PASS" if ok else "FAIL"), kind, "-", repr(s), r)
    print("failures:", bad)
