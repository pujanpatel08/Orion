"""Auto-grader for tool-bench JSON (any harness that writes the shared record format).

uv run python grade.py IN.json OUT.json [--run 1] [--tz-convert]

Implements the DSL in eval/commands.json: eq, in, has, has_any, dt, date, date_in, present;
modes tool / no_tool / either; optional extra tools. Grades run 1 by default.
Items with a "judge" or "answer" note are auto-graded on structure and flagged needs_review.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import re
import sys
from collections import defaultdict
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

EVAL_DIR = Path(__file__).resolve().parent.parent / "eval"
DT_RE = re.compile(
    r"^\s*(\d{4})-(\d{2})-(\d{2})"
    r"(?:[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?)?"
    r"\s*(Z|[+-]\d{2}(?::?\d{2})?)?\s*$"
)
NUMBER_RE = re.compile(r"^-?\d+(?:\.\d+)?$")


# ---------- value parsing ----------


def parse_when(value: Any, tz: ZoneInfo | None) -> tuple[dt.datetime | None, bool, bool]:
    """-> (wall-clock datetime, has_time, had_offset). With tz set, values carrying an offset
    or Z are converted to that zone first; otherwise the wall-clock digits are used as written."""
    if not isinstance(value, str):
        return None, False, False
    m = DT_RE.match(value)
    if not m:
        return None, False, False
    y, mo, d, hh, mi, ss, off = m.groups()
    try:
        wall = dt.datetime(int(y), int(mo), int(d), int(hh or 0), int(mi or 0), int(ss or 0))
    except ValueError:
        return None, False, False
    if off and tz is not None:
        if off == "Z":
            delta = dt.timedelta(0)
        else:
            sign = -1 if off[0] == "-" else 1
            digits = off[1:].replace(":", "")
            delta = sign * dt.timedelta(hours=int(digits[:2]), minutes=int(digits[2:4] or 0))
        wall = wall.replace(tzinfo=dt.timezone(delta)).astimezone(tz).replace(tzinfo=None)
    return wall, hh is not None, off is not None


def as_text(value: Any) -> str:
    if isinstance(value, list):
        return " | ".join(str(v) for v in value)
    return "" if value is None else str(value)


def equal(value: Any, expected: Any) -> tuple[bool, str]:
    if isinstance(expected, bool):
        return value is expected, ""
    if isinstance(expected, (int, float)):
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            return value == expected, ""
        if isinstance(value, str) and NUMBER_RE.match(value.strip()):
            return float(value) == expected, " (number given as string)"
        return False, ""
    return value == expected, ""


def check_rule(rule: dict, present: bool, value: Any, tz: ZoneInfo | None) -> tuple[bool, str]:
    """All ops in one rule must hold. Returns (ok, reason)."""
    notes = []
    for op, exp in rule.items():
        if op == "present":
            ok = present and value not in (None, "", [], {})
            if exp is False:
                ok = not present
            if not ok:
                return False, f"present={exp} but got {value!r}" if present else "missing"
            continue
        if not present:
            return False, "missing"
        if op == "eq":
            ok, note = equal(value, exp)
        elif op == "in":
            hits = [equal(value, e) for e in exp]
            ok, note = any(h[0] for h in hits), next((h[1] for h in hits if h[0]), "")
        elif op == "has":
            ok, note = exp.lower() in as_text(value).lower(), ""
        elif op == "has_any":
            ok, note = any(s.lower() in as_text(value).lower() for s in exp), ""
        elif op in ("dt", "date", "date_in"):
            when, has_time, had_off = parse_when(value, tz)
            note = " (had offset/Z)" if had_off else ""
            if when is None:
                ok = False
                note = " (unparseable datetime)"
            elif op == "dt":
                want, _, _ = parse_when(exp, None)
                ok = has_time and when.replace(second=0) == want
            elif op == "date":
                ok = when.date().isoformat() == exp
            else:
                ok = when.date().isoformat() in exp
        else:
            return False, f"unknown op {op!r}"
        if not ok:
            return False, f"{op} {exp!r} failed on {value!r}{note}"
        if note:
            notes.append(note.strip())
    return True, "; ".join(notes)


# ---------- call matching ----------


def decode_args(raw: Any) -> tuple[dict, str]:
    if isinstance(raw, dict):
        return raw, ""
    if isinstance(raw, str):
        try:
            v = json.loads(raw) if raw.strip() else {}
            return (v, "args were a JSON string") if isinstance(v, dict) else ({}, "args not an object")
        except json.JSONDecodeError:
            return {}, "undecodable args string"
    return {}, f"args of type {type(raw).__name__}"


def call_matches(exp: dict, call: dict, tz: ZoneInfo | None) -> tuple[bool, list[str]]:
    if call["name"] != exp["tool"]:
        return False, [f"name {call['name']} != {exp['tool']}"]
    fails, notes = [], []
    for field, rule in exp.get("args", {}).items():
        ok, why = check_rule(rule, field in call["args"], call["args"].get(field), tz)
        (notes if ok else fails).append(f"{field}: {why}" if why else "")
    return not fails, [f for f in fails if f] if fails else [n for n in notes if n]


def match_calls(expected: list, calls: list, optional: list, tz) -> tuple[bool, str]:
    """Every expected call matched by a distinct actual call (any order); leftover actual calls
    are allowed only if their tool is listed in `optional`."""
    def assign(i: int, pairs: tuple) -> tuple | None:
        if i == len(expected):
            return pairs
        used = {j for _, j in pairs}
        for j in range(len(calls)):
            if j not in used and call_matches(expected[i], calls[j], tz)[0]:
                got = assign(i + 1, pairs + ((i, j),))
                if got is not None:
                    return got
        return None

    pairs = assign(0, ())
    if pairs is None:
        reasons = []
        for e in expected:
            same = [c for c in calls if c["name"] == e["tool"]]
            if not same:
                reasons.append(f"no {e['tool']} call")
            else:  # explain against the first call of the right tool
                reasons.append(f"{e['tool']}: " + "; ".join(call_matches(e, same[0], tz)[1]))
        return False, " | ".join(reasons)
    used = {j for _, j in pairs}
    extras = [c["name"] for j, c in enumerate(calls) if j not in used]
    bad = [x for x in extras if x not in optional]
    if bad:
        return False, f"unexpected extra call(s): {', '.join(bad)}"
    notes = sorted({n for i, j in pairs for n in call_matches(expected[i], calls[j], tz)[1]})
    msg = "all expected calls matched"
    if extras:
        msg += f"; optional extras: {', '.join(extras)}"
    if notes:
        msg += f"; notes: {'; '.join(notes)}"
    return True, msg


def grade_one(cmd: dict, rec: dict | None, tz) -> dict:
    exp = cmd["expect"]
    out = {
        "id": cmd["id"],
        "cat": cmd["cat"],
        "text": cmd["text"],
        "mode": exp["mode"],
        "pass": False,
        "reason": "",
        "needs_review": bool(cmd.get("judge") or exp.get("answer")),
        "judge": cmd.get("judge"),
        "answer": exp.get("answer"),
    }
    if rec is None:
        out["reason"] = "no record"
        return out
    calls, arg_notes = [], []
    for tc in rec.get("tool_calls") or []:
        args, note = decode_args(tc.get("arguments"))
        if note:
            arg_notes.append(f"{tc.get('name')}: {note}")
        calls.append({"name": tc.get("name"), "args": args})
    content = (rec.get("content") or "").strip()
    out["tool_calls"] = calls
    out["content"] = content
    if rec.get("error"):
        out["reason"] = f"error: {rec['error']}"
        return out
    direct_ok = not calls and bool(content)
    if exp["mode"] == "no_tool":
        if calls:
            ok, why = False, f"called tools: {', '.join(c['name'] for c in calls)}"
        elif not content:
            ok, why = False, "empty answer"
        elif NUMBER_RE.match(str(exp.get("answer", ""))) and exp["answer"] not in content:
            ok, why = False, f"answer {exp['answer']} not in reply"
        else:
            ok, why = True, "answered without tools"
    elif exp["mode"] == "either" and direct_ok:
        ok, why = True, "answered directly (check the answer)"
    elif not calls:
        ok, why = False, "no tool call" + (f"; replied: {content[:80]!r}" if content else "")
    else:
        ok, why = match_calls(exp["calls"], calls, exp.get("optional", []), tz)
    if arg_notes:
        why += f" [{'; '.join(arg_notes)}]"
    out["pass"], out["reason"] = ok, why
    return out


def signature(rec: dict) -> str:
    calls = [(tc.get("name"), decode_args(tc.get("arguments"))[0]) for tc in rec.get("tool_calls") or []]
    return json.dumps(sorted(calls, key=lambda c: json.dumps(c, sort_keys=True)), sort_keys=True)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("inp")
    ap.add_argument("out")
    ap.add_argument("--run", type=int, default=1, help="which run to grade (default 1)")
    ap.add_argument(
        "--tz-convert",
        action="store_true",
        help="convert datetimes that carry an offset/Z to the eval timezone before comparing "
        "(default: compare the wall-clock digits as written)",
    )
    a = ap.parse_args()

    spec = json.loads((EVAL_DIR / "commands.json").read_text())
    tz = ZoneInfo(spec["timezone"]) if a.tz_convert else None
    data = json.loads(Path(a.inp).read_text())
    by_model: dict[str, list] = defaultdict(list)
    for r in data["records"]:
        by_model[r["model"]].append(r)

    grades = []
    for model, recs in by_model.items():
        run_recs = {r["id"]: r for r in recs if r.get("run", 1) == a.run}
        cmds = [c for c in spec["commands"] if c["id"] in run_recs]
        results = [grade_one(c, run_recs.get(c["id"]), tz) for c in cmds]
        cats: dict[str, list] = defaultdict(lambda: [0, 0])
        for res in results:
            cats[res["cat"]][0] += res["pass"]
            cats[res["cat"]][1] += 1
        passed = sum(r["pass"] for r in results)
        # Run-to-run consistency of tool calls (temperature 0, seed 1).
        runs = sorted({r.get("run", 1) for r in recs})
        sigs: dict[int, set] = defaultdict(set)
        for r in recs:
            sigs[r["id"]].add(signature(r))
        grades.append(
            {
                "model": model,
                "run_graded": a.run,
                "totals": {
                    "pass": passed,
                    "graded": len(results),
                    "of_commands": len(spec["commands"]),
                    "pct": round(100 * passed / len(results), 1) if results else None,
                    "needs_review": [r["id"] for r in results if r["needs_review"]],
                },
                "by_category": {k: {"pass": v[0], "total": v[1]} for k, v in sorted(cats.items())},
                "consistency": {
                    "runs": runs,
                    "same_tool_calls_all_runs": sum(len(s) == 1 for s in sigs.values()),
                    "of": len(sigs),
                },
                "results": results,
            }
        )

    meta = {
        "grader": "brain/grade.py",
        "input": str(Path(a.inp).name),
        "input_meta": {k: data.get("meta", {}).get(k) for k in ("harness", "model", "timestamp")},
        "datetime_mode": "tz-convert" if a.tz_convert else "wall-clock digits as written",
        "notes": "Auto-grade checks structure and the DSL only. needs_review lists items whose "
        "judge/answer note needs a human look (e.g. answer text, date restriction in #17).",
    }
    Path(a.out).parent.mkdir(parents=True, exist_ok=True)
    Path(a.out).write_text(json.dumps({"meta": meta, "grades": grades}, indent=2, ensure_ascii=False) + "\n")
    for g in grades:
        t = g["totals"]
        print(f"{g['model']}: {t['pass']}/{t['graded']} pass (run {a.run})")
        for cat, v in g["by_category"].items():
            print(f"  {cat:<15} {v['pass']}/{v['total']}")
        for r in g["results"]:
            flag = "PASS" if r["pass"] else "FAIL"
            print(f"  #{r['id']:>2} {flag} {r['reason']}")
    print(f"wrote {a.out}", file=sys.stderr)


if __name__ == "__main__":
    main()
