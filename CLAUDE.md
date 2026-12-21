# Orion: notes for coding agents

Orion is a personal macOS assistant: a Swift menubar app (UI, voice, every macOS permission) plus a local Python "brain" (agent loop, memory, scheduler, policy). The full design is in `docs/superpowers/specs/2026-12-18-orion-design.md`. Read it before changing architecture. Raw research with sources is in `docs/research/`.

Status (2026-12-21): M1 skeleton built, installed and checked (plan: `docs/superpowers/plans/2026-12-19-orion-m1-skeleton.md`); persona signed off at 25/30. Chat window and push-to-talk voice built and installed as build 44 (plan: `docs/superpowers/plans/2026-12-20-chat-and-voice.md`); owner checked it on 2026-12-21 ("looks pretty good" for a first iteration). "Hey Orion" wake word and voice latency built and installed (now build 50: original icon plus Orion's belt; wake also answers to hi/hello/yo/excuse me Orion, a greeting mid-sentence, and ", Orion?" at the end) (plan: `docs/superpowers/plans/2026-12-21-wake-word.md`; numbers: `docs/results/2026-12-21-voice-latency.md`): push-to-talk meets the 1.0 s goal (median about 0.6 s), wake misses it (warm median about 1.3 s; tuning is a later task). Owner checked it on 2026-12-21: all good. Not yet done: a CPU sample on the installed build with the switch on. Parked by the owner: the macOS mic indicator while listening (it cannot be hidden; options were pause-when-away or a toggle shortcut). Still open in M1, owner-only: seeding the profile from the Claude export and an about-me doc (Task 28), and turning on Open at login. M0 results: `spikes/m0-bench/RESULTS.md`.

Rules that are easy to break:
- **Personal data never goes in the repo.** Runtime data lives in `~/Library/Application Support/Orion/`; `.gitignore` is a second line of defense, not the plan.
- **Only Orion.app touches macOS-protected resources** (mic, speech, Accessibility, Apple Events, screen, EventKit). The brain asks the app to act over the local WebSocket. Never call TCC-protected APIs from Python.
- **Signing must stay stable:** free Personal Team "Apple Development" identity, fixed bundle ID, always installed at `/Applications/Orion.app`. Ad-hoc builds or bundle-ID changes reset every permission grant (painful on macOS 27.3).
- **Swift for AI agents:** default MainActor isolation, Xcode synchronized folder groups, small files.
- **Safety lives in code, not prompts:** the policy tiers (AUTO / CONFIRM / NEVER) are enforced in both the brain and the Swift executor.
- **Web searches never contain personal details:** every query goes through the PII scrubber.
- **Ollama:** pass `num_ctx` on every request (32768 for the chat model, 2048 for embeddings) and never trust the server default. Keep the prompt prefix static so Ollama's prefix cache hits (a miss cost 1.76 s in M0).
- **App build/test:** `xcodebuild -project app/Orion.xcodeproj -scheme Orion -destination 'platform=macOS' -derivedDataPath build/dd.noindex -allowProvisioningUpdates [build|test]`.
- **Brain tests:** `cd brain && uv run pytest` (offline; no network, no real Ollama).
