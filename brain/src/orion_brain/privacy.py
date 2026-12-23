"""What may not leave the Mac in a web search without the owner seeing the exact words first."""
from __future__ import annotations

import re
from collections.abc import Iterable

_PATTERNS = re.compile("|".join([
    r"[\w.+-]+@[\w-]+\.\w+",                                             # email
    r"\+?\d[\d\s().-]{7,}\d",                                            # phone, card, account
    r"\b\d{1,5}\s+(?:\w+\s+){1,3}(?:street|st|avenue|ave|road|rd|drive|dr|lane|ln|court|ct|blvd|boulevard)\b",
]), re.I)
_CAP = re.compile(r"\b[A-Z][a-z]{2,}\b")
# Capitalised in a fact without being anyone's name.
_COMMON = {"The", "This", "That", "Has", "Have", "Owner", "User", "Orion", "Claude", "English", "American", "Monday", "Tuesday",
           "Wednesday", "Thursday", "Friday", "Saturday", "Sunday", "January", "February", "March", "April", "May", "June", "July",
           "August", "September", "October", "November", "December", "Apple", "Mac", "Google"}


def private_terms(facts: Iterable, categories: tuple[str, ...] | None = ("identity", "person")) -> frozenset[str]:
    """Names from the owner's own identity and the people in their life, lower case. No categories: names from every fact."""
    out: set[str] = set()
    for f in facts:
        if categories is not None and f["category"] not in categories:
            continue
        text = f["text"]
        for m in _CAP.finditer(text):
            # A sentence's first word is capitalised anyway; it counts only when another name or a verb follows it.
            if m.start() == 0 and not re.match(r"[A-Z][a-z]+(?:'s| [A-Z]| is\b| and\b)", text):
                continue
            if m.group() not in _COMMON:
                out.add(m.group().lower())
    return frozenset(out)


def is_personal(query: str, terms: frozenset[str], known: frozenset[str] = frozenset(), owner_text: str = "") -> bool:
    """`terms` always ask. `known` (any other name in the profile) asks when the model added it and the owner didn't say it."""
    words, said = (set(re.findall(r"[^\W\d_]+", s.lower())) for s in (query, owner_text))
    return bool(_PATTERNS.search(query)) or bool(words & terms) or bool((words & known) - said)
