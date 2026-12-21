from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def test_policy_fixture_in_sync():
    brain = ROOT / "brain/tests/policy_cases.json"
    app = ROOT / "app/OrionTests/Fixtures/policy_cases.json"
    assert app.exists(), "copy brain/tests/policy_cases.json to app/OrionTests/Fixtures/"
    assert brain.read_bytes() == app.read_bytes()
