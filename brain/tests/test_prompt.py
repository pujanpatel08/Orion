from datetime import datetime
from zoneinfo import ZoneInfo

from orion_brain.persona.checks import check
from orion_brain.persona.stream_filter import split_sentences
from orion_brain.prompt import (CORRECTIVE_NOTE, REPLY_REMINDER, PrefixHolder, build_messages, build_prefix,
                                load_examples, load_rules, load_tools_rules)
from orion_brain.sessions import Msg
from orion_brain.tokens import estimate_tokens

NOW = datetime(2026, 12, 16, 14, 30, tzinfo=ZoneInfo("America/New_York"))
CARD = "## Preferences\n- Takes coffee black."


def test_rules_fit_400_tokens(): assert estimate_tokens(load_rules()) <= 400


def test_examples_count_and_pass_the_filter():
    ex = load_examples()
    assert 6 <= len(ex) <= 10
    for _, reply in ex:
        assert not check(reply).any() and len(split_sentences(reply)) <= 2 and len(reply.split()) <= 40


def test_prefix_is_static_and_ends_with_the_tools_block():
    p = build_prefix(CARD)
    assert p == build_prefix(CARD) and "Current time" not in p and "2026" not in p
    assert "## About the owner\n" + CARD + "\n\n## Tools\n" in p
    assert p.endswith("## Tools\n" + load_tools_rules())
    assert build_prefix("").endswith("## About the owner\nNothing yet.\n\n## Tools\n" + load_tools_rules())


def test_tools_block_is_small():
    assert estimate_tokens(load_tools_rules()) <= 150


def test_tool_messages_sit_between_user_and_tail():
    tm = [{"role": "assistant", "content": "", "tool_calls": []}, {"role": "tool", "content": "{}"}]
    msgs = build_messages("P", [], "x", NOW, "America/New_York", tool_messages=tm)
    assert msgs[1:4] == [{"role": "user", "content": "x"}, *tm]
    assert msgs[-1]["role"] == "system" and len(msgs) == 5


def test_message_layout():
    p = build_prefix(CARD)
    msgs = build_messages(p, [Msg("user", "hi"), Msg("assistant", "Hey.")], "what's up", NOW, "America/New_York")
    assert msgs[0] == {"role": "system", "content": p}
    assert msgs[1:4] == [{"role": "user", "content": "hi"}, {"role": "assistant", "content": "Hey."},
                         {"role": "user", "content": "what's up"}]
    assert msgs[-1] == {"role": "system", "content": "Current time: Wednesday, December 16, 2026, 2:30 PM (America/New_York). "
                        + REPLY_REMINDER}


def test_corrective_note_goes_in_the_tail():
    msgs = build_messages("P", [], "x", NOW, "America/New_York", corrective_note=CORRECTIVE_NOTE)
    assert msgs[0]["content"] == "P" and msgs[-1]["content"].endswith(CORRECTIVE_NOTE)


def test_prefix_holder_versions_on_change():
    h = PrefixHolder()
    assert h.set_card(CARD) is True and h.version == 1
    assert h.set_card(CARD) is False and h.version == 1


def test_act_reminder_only_on_the_first_round_of_a_tool_turn():
    from orion_brain.prompt import ACT_REMINDER
    plain = build_messages("P", [], "x", NOW, "America/New_York")
    assert ACT_REMINDER not in plain[-1]["content"]
    first = build_messages("P", [], "x", NOW, "America/New_York", tools=True)
    assert first[-1]["content"].endswith(ACT_REMINDER) and first[0] == plain[0]
    after = build_messages("P", [], "x", NOW, "America/New_York", tools=True, tool_messages=[{"role": "tool", "content": "{}"}])
    assert ACT_REMINDER not in after[-1]["content"]
