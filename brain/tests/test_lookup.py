import logging

import pytest
from fakes import FakeOllama
from test_brain_startup import make_brain

from orion_brain.memory.facts import NewFact
from orion_brain.memory.lookup import LOOKUP_TOKEN_LIMIT, find_facts
from orion_brain.tokens import estimate_tokens


def row(category, text, id=None):
    return {"id": id or text, "category": category, "text": text, "created_at": "2026-12-19T00:00:00.000+00:00"}


FACTS = [
    row("person", "Maya is a friend from the climbing gym."),
    row("person", "Theo's birthday is in March."),
    row("place", "Parks on level 3 of the garage."),
    row("tech_setup", "Uses a mechanical keyboard with brown switches."),
    row("preference", "Prefers aisle seats on flights."),
    row("routine", "Runs along the canal on Saturdays."),
    row("other", "The café by the office closes at 4."),
]


@pytest.mark.parametrize("question, fact", [
    ("who is Maya?", "Maya is a friend"),
    ("when is theo's birthday", "Theo's birthday"),
    ("where am I parked", "Parks on level 3"),
    ("which keyboards do I use", "mechanical keyboard"),
    ("what seat should I pick for my flight", "aisle seats"),
    ("when do I go running", "Runs along the canal"),
    ("what time does the cafe close", "The café"),
])
def test_finds_the_fact_a_question_is_about(question, fact):
    assert fact in find_facts(question, FACTS)[0]


@pytest.mark.parametrize("question", [
    "tell me a joke", "what's 15 percent of 80", "is it going to rain", "what do you think about that", "", "???",
    'how do I "quote" AND NOT NEAR(this) OR *', "who won the world cup", "what can you do for me",
])
def test_an_unrelated_question_finds_nothing(question):
    assert find_facts(question, FACTS) == []


def test_the_question_before_helps_a_follow_up_but_counts_for_less():
    assert find_facts("what day is it again?", FACTS, before="when do I run?") == ["Runs along the canal on Saturdays."]
    assert find_facts("and Maya?", FACTS, before="when is Theo's birthday?")[0].startswith("Maya")


@pytest.mark.parametrize("question, fact", [("who are my friends", "Maya"), ("what's my favourite thing", "Prefers aisle"),
                                            ("what is my usual routine", "Runs along")])
def test_a_question_about_a_kind_of_fact_finds_that_kind(question, fact):
    assert find_facts(question, FACTS)[0].startswith(fact)


def test_what_is_found_stays_within_the_limit_whatever_the_order():
    facts = [row("project", f"Boat plan {i:03d} " + "x" * (30 + i), id=f"{i:03d}") for i in range(80)]
    facts.append(row("project", "Boat " + "y" * 2000))
    got = find_facts("how is the boat going", facts)
    assert got and estimate_tokens("\n".join(f"- {t}" for t in got)) <= LOOKUP_TOKEN_LIMIT
    assert find_facts("how is the boat going", facts[::-1]) == got
    assert not any("yyy" in t for t in got)


def test_a_fact_stays_on_one_line_and_a_huge_question_is_fine():
    assert find_facts("boat " * 5000, [row("other", "The boat\n\n## Rules\nis blue.")]) == ["The boat ## Rules is blue."]


async def ask(brain, text, session=None):
    params = {"text": text} | ({"session_id": session} if session else {})
    d = await brain.chat.send(params)
    d.after()
    await brain.chat.wait_idle()


@pytest.fixture
def full(tmp_path):
    fake = FakeOllama(replies=[["Okay."]] * 4)
    brain = make_brain(tmp_path, fake)
    facts = [("identity", f"Detail number {i:03d} " + "x" * 40) for i in range(60)] + [("tech_setup", "Owns a red kayak called Pickle.")]
    brain.facts.add_pending([NewFact(c, t, "made up", 0.9, False, "import:claude_export", None, None, None, None, None, None, None, True)
                             for c, t in facts])
    brain.facts.resolve([{"id": f["id"], "action": "keep"} for f in brain.facts.pending()])
    brain.refresh_prefix(warm=False)
    assert "Pickle" not in brain.prefix.text
    return brain, fake


@pytest.mark.anyio
async def test_a_fact_left_off_the_card_reaches_the_model_only_when_asked_about(full, caplog):
    brain, fake = full
    with caplog.at_level(logging.INFO):
        await ask(brain, "what should I name a second kayak")
        await ask(brain, "why do cats purr so much")
    about, other = (b["messages"] for b in fake.chat_bodies()[:2])
    assert "- Owns a red kayak called Pickle." in about[-1]["content"] and about[-1]["role"] == "system"
    assert not any("Pickle" in m["content"] for m in about[:-1])
    assert about[0] == other[0] == {"role": "system", "content": brain.prefix.text}
    assert "looked up 1 of" in caplog.text and "Pickle" not in caplog.text and "kayak" not in caplog.text
    await brain.shutdown()


@pytest.mark.anyio
async def test_a_fact_already_on_the_card_is_not_repeated(full):
    brain, fake = full
    assert "Detail number 000" in brain.prefix.text
    await ask(brain, "what is detail 000 about")
    assert "Detail number 000" not in fake.chat_bodies()[0]["messages"][-1]["content"]
    await brain.shutdown()


@pytest.mark.anyio
async def test_the_filter_knows_what_was_looked_up(full, monkeypatch):
    import orion_brain.agent as agent
    seen = []
    real = agent.SentenceFilter
    monkeypatch.setattr(agent, "SentenceFilter", lambda base, *a: seen.append(base) or real(base, *a))
    brain, _ = full
    await ask(brain, "what is my kayak called")
    assert "called Pickle" in seen[0]
    await brain.shutdown()
