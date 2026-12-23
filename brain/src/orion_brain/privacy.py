"""What may not leave the Mac in a web search without the owner seeing the exact words first."""
from __future__ import annotations

import re
import unicodedata
from collections.abc import Iterable

_PATTERNS = re.compile("|".join([
    r"[\w.+-]+@[\w-]+\.\w+",                                             # email
    r"\+?\d[\d\s().-]{7,}\d",                                            # phone, card, account
    r"\b\d{1,5}\s+(?:\w+\s+){1,3}(?:street|st|avenue|ave|road|rd|drive|dr|lane|ln|court|ct|blvd|boulevard)\b",
]), re.I)
_WORD = re.compile(r"[^\W\d_]+")  # any alphabet: names and queries are split the same way
# Capitalised in a fact without being anyone's name.
_COMMON = {"The", "This", "That", "Has", "Have", "Owner", "User", "Orion", "Claude", "English", "American", "Monday", "Tuesday",
           "Wednesday", "Thursday", "Friday", "Saturday", "Sunday", "January", "February", "March", "April", "May", "June", "July",
           "August", "September", "October", "November", "December", "Apple", "Mac", "Google",
           # how a fact starts when it does not start with a name
           "A", "An", "Is", "Was", "Are", "In", "On", "At", "His", "Her", "Their", "My", "They", "He", "She", "It", "Name", "Named", "Goes",
           "Works", "Lives", "Likes", "Loves", "Studies", "Follows", "Uses", "Prefers", "Wants", "Plays", "Owns", "Born", "Age", "Aged",
           "Speaks", "Attends", "Married", "Dating", "Friend", "Friends", "Brother", "Sister", "Mother", "Father", "Mom", "Dad", "Partner"}


def private_terms(facts: Iterable, categories: tuple[str, ...] | None = ("identity", "person")) -> frozenset[str]:
    """Names from the owner's own identity and the people in their life, lower case. No categories: names from every fact."""
    out: set[str] = set()
    for f in facts:
        if categories is not None and f["category"] not in categories:
            continue
        text = f["text"]
        # Better one card too many than a name let through: every capitalised word counts unless it is a common one.
        for w in _WORD.findall(unicodedata.normalize("NFKC", text)):
            if len(w) > 1 and w[0].isupper() and w not in _COMMON:
                out.add(w.lower())
    return frozenset(out)


def is_personal(query: str, terms: frozenset[str], known: frozenset[str] = frozenset(), owner_text: str = "") -> bool:
    """`terms` always ask. `known` (any other name in the profile) asks when the model added it and the owner didn't say it."""
    words, said = (set(_WORD.findall(unicodedata.normalize("NFKC", s).lower())) for s in (query, owner_text))
    return bool(_PATTERNS.search(query)) or bool(words & terms) or bool((words & known) - said)
