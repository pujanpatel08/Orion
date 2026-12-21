import json
from datetime import datetime, timezone
from pathlib import Path

import pytest

from orion_brain.tools.policy import decide
from orion_brain.tools.registry import Tier

NOW = datetime(2026, 12, 21, 12, 0, tzinfo=timezone.utc)
CASES = json.loads((Path(__file__).parent / "policy_cases.json").read_text())


def _id(c):
    return f"{c['tool']}-{c['expect_reason']}-{c['owner_text'][:20]}-{c['tainted']}"


def test_enough_cases():
    assert len(CASES) >= 40


@pytest.mark.parametrize("c", CASES, ids=_id)
def test_policy_case(c):
    d = decide(c["tool"], c["args"], c["owner_text"], c["tainted"], NOW)
    assert (d.tier.name, d.reason) == (c["expect_tier"], c["expect_reason"]), d


def test_never_cases_have_no_bypass():
    nevers = [c for c in CASES if c["expect_tier"] == "NEVER"]
    assert nevers
    for c in nevers:
        for tainted in (False, True):
            for owner in (c["owner_text"], f"{c['tool'].replace('_', ' ')} {json.dumps(c['args'])}"):
                d = decide(c["tool"], c["args"], owner, tainted, NOW)
                assert d.tier == Tier.NEVER, (c, tainted, owner)


def test_tier_ordering():
    assert max(Tier.AUTO, Tier.CONFIRM) == Tier.CONFIRM
    assert max(Tier.CONFIRM, Tier.NEVER) == Tier.NEVER


def test_naive_now_is_local_time_not_a_crash():
    args = {"title": "call the dentist", "due": "2026-12-22T10:00:00+00:00"}
    d = decide("create_reminder", args, "remind me to call the dentist", False, datetime(2026, 12, 21, 12))
    assert (d.tier, d.reason) == (Tier.AUTO, "named")
