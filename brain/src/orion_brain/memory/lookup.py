"""Finds the saved facts one question is about, by its words. The profile card holds only some facts; these are for the rest.

Word search, not embeddings: there are dozens of facts, and an embedding model would hold about 1 GB of memory."""

from __future__ import annotations

import re
import sqlite3
import unicodedata
from collections.abc import Mapping, Sequence

from orion_brain.tokens import estimate_tokens

LOOKUP_TOKEN_LIMIT = 200
MAX_TERMS = 40  # a pasted page is not a question about the owner
BEFORE_WEIGHT = 0.5  # the message before, for a follow-up like "when does she get back"

# Words that say nothing about the topic. Verbs most facts start with ("Uses", "Likes") are here too.
_STOP = frozenset("""
a about again all also am an and any anything are as ask at be because been before being best better but by can cannot could day did
do does doing don done each else ever every few find for from get gets getting give go goes going gone good got had has have having he
hello help her here hers hey hi him his how if in into is isn it its just know let like liked likes ll long look lot make makes making
many may me mean might mine more most much must my near need needs new next no not now of off ok okay on one only or orion other our out
over own owner owns please put re really right said same say says see she should show so some something still such sure take talk tell
than thank thanks that the their them then there these they thing things think this those time to today too try two up us use used uses
using ve very want wants was way we well were what when where which while who whom whose why will with won would yes yet you your
""".split())
_FOLLOW_UP = re.compile(r"\b(?:he|she|it|they|him|her|his|hers|its|them|their|that|those|there|one)\b", re.I)
_ABOUT_ME = re.compile(r"\b(?:i|me|my|mine|i'm|i’m)\b", re.I)
# "What are my hobbies" shares no word with "Plays chess on Sundays", so these point at a whole kind of fact.
_KINDS = (
    ("person", r"friends?|family|relatives?|who"), ("place", r"where|address|city"), ("interest", r"hobby|hobbies|interests?"),
    ("project", r"projects?|working on"), ("routine", r"routines?|habits?|usually"), ("preference", r"favou?rites?|prefer"),
    ("work_school", r"job|work|school|classes|major"), ("identity", r"birthday|age|how old"), ("tech_setup", r"laptop|computer|setup|gear"),
)


def find_facts(question: str, facts: Sequence[Mapping], *, before: str = "") -> list[str]:
    """Texts of the facts that share a word with the question, best first, within LOOKUP_TOKEN_LIMIT."""
    facts = sorted(facts, key=lambda f: (f["created_at"], f["id"]))
    scores: dict[int, float] = {}
    asked = [(_terms(question), 1.0), (_terms(before) if _FOLLOW_UP.search(question) else [], BEFORE_WEIGHT)]
    if facts and any(terms for terms, _ in asked):
        conn = sqlite3.connect(":memory:")
        try:
            conn.execute("CREATE VIRTUAL TABLE f USING fts5(text, tokenize='porter unicode61 remove_diacritics 2')")
            conn.executemany("INSERT INTO f (rowid, text) VALUES (?, ?)", enumerate((f["text"] for f in facts), 1))
            for terms, weight in asked:
                if terms:
                    # Every term is quoted, so nothing in the question is read as search syntax.
                    query = " OR ".join(f'"{t}"' for t in terms)
                    for n, rank in conn.execute("SELECT rowid, bm25(f) FROM f WHERE f MATCH ?", (query,)):
                        scores[n - 1] = scores.get(n - 1, 0.0) - rank * weight
        finally:
            conn.close()
    order = sorted(scores, key=lambda i: (-scores[i], i))
    if not order and _ABOUT_ME.search(question) and len(question) <= 200:
        kinds = {kind for kind, words in _KINDS if re.search(rf"\b(?:{words})\b", question, re.I)}
        order = [i for i, f in enumerate(facts) if f["category"] in kinds]
    out: list[str] = []
    for i in order:
        text = " ".join(facts[i]["text"].split())  # one line each, so a fact can't look like a new section
        if estimate_tokens(as_lines(out + [text])) <= LOOKUP_TOKEN_LIMIT:
            out.append(text)
    return out


def as_lines(texts: Sequence[str]) -> str:
    return "\n".join(f"- {t}" for t in texts)


def _terms(text: str) -> list[str]:
    words = re.findall(r"[^\W_]+", unicodedata.normalize("NFKC", text).casefold())
    return list(dict.fromkeys(w for w in words if len(w) > 1 and w not in _STOP))[:MAX_TERMS]
