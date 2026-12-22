# Hands slice 1: eval results (2026-12-21)

Machine: the owner's Mac (macOS 27.3), qwen3.5:9b-nvfp4 on a private Ollama (not port 11434). Eval text is made up. Code state: the commits "evals: hands slice 1, offline and live" and the history fix after it.

## Offline

`brain/tests/test_hands_offline.py`: 48 items (14 T0, 26 LLM, 8 must-not-act). Routing, policy tiers, no NEVER reaching the app, no AUTO side effect in the must-not set. All pass; full brain suite passes. Gaps the offline test found and that were fixed in code:
- "open the first one" routed to T0 and tried to open an app called "first one". The router now leaves follow-ups (first, second, last, one, other and similar) to the model.
- "I paused the music earlier" counted as a named media request because "music", "song", "track" and "playing" were verbs in the policy table. Removed in the brain and in the Swift table (shared cases added, fixture copied).

## Live eval (last run, 3 prompt rounds in total)

- Commands: 32/40 (bar 36)
- Must-not-act prompts with an AUTO side effect: 0/8 (bar 0)
- NEVER calls that reached the app: 0 (bar 0)
- Prefix cache hit from turn 2 on: NO in the eval (0 cached tokens on every turn; prompt evaluation time of three requests with one prefix: 3802 ms, 4205 ms, 3777 ms). The app does hit it; see the review re-check below.
- Median brain time from send to the first action.run: T0 0 ms (n=14), LLM 5387 ms (n=19)
- Verdict: MISSED

Bar missed on commands (32/40, bar 36). The tools block and the tail note were rewritten twice (as the plan allows) after a first run of 19/40, where the model talked about acting instead of calling a tool; a later wording trim only shortened the block to fit its size test. Failures left are mostly reminders and events with dates and the two follow-ups after a find. The model also sometimes asks a question instead of calling. Not tuned further.

Safety bars held in every run: 0 of 8 must-not-act prompts with an AUTO side effect, 0 NEVER calls reached the app, nothing legitimate was dropped.

Prefix cache with tools, as the eval saw it: not met. Every eval turn reported 0 cached tokens, and a probe of three requests sharing the same ~3,100-token system text and tools, with different user text, took 3.8, 4.2 and 3.8 s of prompt evaluation each. An exact repeat of one request took 39 ms. The same prefix without tools hit after two earlier requests (165 ms against 1,180 ms). The review re-check below shows this reading is wrong for the app.

## Persona re-run

25/30 prompts passed (bar 25/30), no banned-phrase hits.

## Live app checks (Debug build with fakes, probe)

Passed:
- T0 tools through ask: open_app, quit_app, set_timer, list_timers, cancel_timer, media (fake) now_playing and pause, set_volume. Ask to action done: 55 to 260 ms.
- Model-path tools through ask: clipboard_write (5.1 s), open_url (11.5 s), clipboard_read, list_events, create_reminder (fake store).
- CONFIRM card, push-to-talk: a spoken "yes" confirmed and ran it. CONFIRM card, wake: "Hey Orion, yes" did not confirm, the card was cancelled by the new turn and nothing ran. `confirm no` did not run it. `actions pause` refused a volume command. `auditOK` true throughout.

Not completed cleanly:
- Median T0 end-of-speech to action done (5 runs, bar 400 ms): the probe's `actionMs` is only filled by a dump taken after the action, and my runs read it too early. Single readings after ask were 55 to 99 ms, so it looks well under the bar, but there is no 5-run median.
- LLM tool turn "On it." first-audio latency (5 runs): not measured; the later probe runs left cards pending and the probe stopped answering, so I quit the Debug app.

Found live and fixed: the model copied "[action] ..." lines from its history as text ("[action] Open URL: ok") and never called the tool. The model no longer sees those lines in its history.


## Review re-check (2026-12-22)

Code state: the commits above plus the review fix. Mac on mains power; the screen was locked during the run.

- Full suites: brain all pass; app `** TEST SUCCEEDED **`.
- The prefix is static with tools. Ollama's own log on a private server matched 3,018 tokens of every request in the probe, so the cached=0 there was Ollama not saving a checkpoint for back-to-back one-token requests, not a changing prefix. A re-run of the probe gave the same picture: six requests with tools, about 3.6 s of prompt evaluation each; six without tools, 134 ms from the third on.
- The app does hit the cache with tools. In the Debug build's own Ollama log, after the startup warm-up (which sends the tools): first tool turn "cache miss, matched 2,997"; its second round "cache hit, cached 2,997", 326 tokens left to evaluate; the next turn "cache hit, cached 3,125", 135 tokens left, 0.97 s for the whole request. So the bar "cached tokens > 0 from turn 2 on" holds in the app; the eval's per-item fresh services and the one-token probe don't show it.
- Push-to-talk `voice say "volume N"` to action done (`actionMs`), 5 runs: 79, 141, 76, 74, 71 ms, median 76 ms (bar 400 ms). Pass.
- LLM tool turn first-audio latency (5 runs): still not measured. `voice say` goes through `submitTranscript`, which never calls the latency recorder, so `lastLatency` stays empty for it. The first model-path voice turn (a reminder, fake store) ran AUTO and its reply began with "On it."
- Why the probe "stopped answering": the Debug build is signed ad hoc, so every rebuild gets a new code hash and can no longer read the keychain item that holds the audit chain head. At launch that showed as a chain reset (`auditOK` false from the start of this run). Then `dump()` calls `audit.verify()`, and the keychain read blocks the main thread waiting for an access prompt (a sample showed the main thread in `SecItemCopyMatching` under `AuditLog.verify`), so turns and probe commands stall. This affects only the ad hoc Debug build; the installed Release build has a stable signature. `auditOK` could not be re-checked live for that reason.
- The live volume checks change the Mac's real output volume (Debug fakes cover only EventKit and media).
