# Orion: notes for coding agents

Orion is a personal macOS assistant: a Swift menubar app (UI, voice, every macOS permission) plus a local Python "brain" (agent loop, memory, scheduler, policy). The full design is in `docs/superpowers/specs/2026-12-18-orion-design.md`. Read it before changing architecture. Raw research with sources is in `docs/research/`.

Status (2026-12-18): design draft, approach pending the owner's pick. No code yet.

Rules that are easy to break:
- **Personal data never goes in the repo.** Runtime data lives in `~/Library/Application Support/Orion/`; `.gitignore` is a second line of defense, not the plan.
- **Only Orion.app touches macOS-protected resources** (mic, speech, Accessibility, Apple Events, screen, EventKit). The brain asks the app to act over the local WebSocket. Never call TCC-protected APIs from Python.
- **Signing must stay stable:** free Personal Team "Apple Development" identity, fixed bundle ID, always installed at `/Applications/Orion.app`. Ad-hoc builds or bundle-ID changes reset every permission grant (painful on macOS 27.3).
- **Swift for AI agents:** default MainActor isolation, Xcode synchronized folder groups, small files.
- **Safety lives in code, not prompts:** the policy tiers (AUTO / CONFIRM / NEVER) are enforced in both the brain and the Swift executor.
- **Web searches never contain personal details:** every query goes through the PII scrubber.
- **Ollama:** set `OLLAMA_CONTEXT_LENGTH=32768`. On this 24 GB Mac it otherwise defaults to 4K and silently truncates prompts. Cap the embedding model's `num_ctx`.
