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
_WORD = re.compile(r"[^\W\d_]+")  # any alphabet


# Latin letters Unicode does not take apart into a plain letter and a mark.
_LETTERS = str.maketrans({"ł": "l", "ø": "o", "đ": "d", "ð": "d", "ħ": "h", "ı": "i", "ŧ": "t", "æ": "ae", "œ": "oe", "þ": "th",
                          "ŋ": "n", "ĸ": "k", "ə": "e", "ɓ": "b", "ɗ": "d", "ƙ": "k"})


def _words(text: str) -> list[tuple[str, str]]:
    """Each word as written and as compared (no case, no accents). Facts, queries and the owner's words all come
    through here, so a name can't be split or spelled one way in a fact and another in a search."""
    def plain(w: str) -> str:
        return "".join(c for c in unicodedata.normalize("NFKD", w.casefold()) if not unicodedata.combining(c)).translate(_LETTERS)
    # Marks that NFKC can't join to their letter would split the word, so they go first.
    joined = "".join(c for c in unicodedata.normalize("NFKC", text) if not unicodedata.combining(c))
    return [(w, plain(w)) for w in _WORD.findall(joined)]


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
        for w, plain in _words(text):
            if len(w) > 1 and w[0].isupper() and w not in _COMMON:
                out.add(plain)
    return frozenset(out)


def own_words(query: str, owner_text: str) -> str | None:
    """A query holding nothing but words the owner just said, so nothing Orion read can be in it. The model's own when
    it added none; the owner's sentence when the model only reworded it (most of its words are theirs); else None."""
    asked, said = (set(re.findall(r"\w+", unicodedata.normalize("NFKC", s).casefold())) for s in (query, owner_text))
    if not asked:
        return None
    if asked <= said:
        return query
    return owner_text if len(asked & said) * 2 > len(asked) and len(owner_text) <= 200 else None


def is_personal(query: str, terms: frozenset[str], known: frozenset[str] = frozenset(), owner_text: str = "") -> bool:
    """`terms` always ask. `known` (any other name in the profile) asks when the model added it and the owner didn't say it."""
    words, said = ({plain for _, plain in _words(s)} for s in (query, owner_text))
    return bool(_PATTERNS.search(unicodedata.normalize("NFKC", query))) or bool(words & terms) or bool((words & known) - said)
