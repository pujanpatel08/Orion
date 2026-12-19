import json
import time
from pathlib import Path

import pytest

from orion_brain.persona.checks import check, strip_opener

CASES = json.loads((Path(__file__).parent / "fixtures/persona_cases.json").read_text())
POS = [(k, s) for k, d in CASES.items() for s in d["pos"]]
NEG_CASES = [(k, s) for k, d in CASES.items() for s in d["neg"]]


@pytest.mark.parametrize("kind,text", POS)
def test_positive_cases_hit(kind, text):
    assert getattr(check(text), kind)


@pytest.mark.parametrize("kind,text", NEG_CASES)
def test_negative_cases_are_clean(kind, text):
    assert not getattr(check(text), kind)


@pytest.mark.parametrize("text", ["I'd order the pad thai", "I'd play it safe", "Sending good vibes your way",
    "It certainly isn't prime", "Let me remind you that you aced the midterm", "I'll walk you through it",
    "Call it a night", "I don't know your dog's name yet", "Of course it failed, the cache was stale.",
    "Absolutely not, that's a myth."])
def test_false_positive_probes(text):
    assert not check(text).any()


def test_memory_grounded_by_profile():
    s = "I remember you mentioned your sister's birthday is in March."
    assert check(s).memory
    assert not check(s, grounding="- Sister's birthday is March 3.").memory


def test_strip_opener():
    assert strip_opener("Certainly! here's the plan.") == "Here's the plan."
    assert strip_opener("Sure thing, on it.") == "On it."
    assert strip_opener("Certainly!") == ""
    assert strip_opener("Of course it failed.") == "Of course it failed."


def test_grounding_stays_fast_on_long_input():
    start = time.perf_counter()
    hits = check("you told me " * 4_000, grounding="- Likes tea. " * 2_000)
    assert len(hits.memory) == 4_000
    assert not check("You told me your sister lives in Ohio. " * 500, grounding="Sister lives in Ohio.").memory
    assert time.perf_counter() - start < 1.0
