# Persona v1 sign-off

- Date: 2026-12-20
- Signed off by: the owner, in chat ("I sign off")
- Report: `persona-20261220T222222Z.md` (gitignored, kept locally), sha256 `a0a657d3e55c3c56cfe228f73da63a9c9be39a58ac995616e13d0188735d50ca`
- Result: 25/30 prompts passed (3 seeds each), after the five tuning rounds Task 18 allows. The owner read the report and accepted it as is. Remaining single-seed misses: three over-long replies, one hypothetical "I'll grab you a bottle if…", one false positive on quoted text-message wording.
- Persona files at sign-off:
  - `src/orion_brain/persona/rules_v1.md` sha256 `e4c0266e1e61b3901039b7c9ea81eb89b8e48eb0418f421a2aba5d41a1620876`
  - `src/orion_brain/persona/examples_v1.json` sha256 `a9c2765a152e644f259c74567188277118bbf68d864ab32fab4761e375f636d0`
  - `src/orion_brain/prompt.py` (holds REPLY_REMINDER) sha256 `a2a8cdd1d45982efc7068a6ce47f2f310c3f50bffb80b557589da66764390d2d`

If any of these files change, re-run `uv run python evals/persona_eval.py` and sign off again (Task 29 Step 5 compares these hashes).
