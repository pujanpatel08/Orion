# Orion

A personal, Jarvis-style AI assistant that lives on my Mac. Talk or type to it ("hey Orion"), and it answers, does things on the Mac, runs scheduled automations, and learns how I work and talk over time. It runs entirely on local, free, open models; Claude Code takes the heavy lifting on my existing subscription.

**Status:** a menubar app with a hotkey popup and a chat window (past conversations, bubbles) that chats with a local model, plus push-to-talk: hold the hotkey or the mic button, speak, and Orion answers out loud. You can also turn on "Listen for 'Hey Orion'" in Settings → Voice to talk hands-free (off by default). Orion can also act on your Mac: open and quit apps, open sites and files, search with Spotlight, set the volume and timers, use the clipboard, control Spotify or Music, and add reminders and calendar events. Anything risky shows a card to confirm first, and "undo that" reverses the last action.

- Design: [docs/superpowers/specs/2026-12-18-orion-design.md](docs/superpowers/specs/2026-12-18-orion-design.md)
- Research: [docs/research/2026-12-18-stack-research.md](docs/research/2026-12-18-stack-research.md)

## The idea in one picture

```
"hey Orion"  ─►  Orion.app (Swift: popup · menubar · voice · Mac permissions)
                      │  local WebSocket
                      ▼
                 brain (Python: agent · memory · scheduler · safety rules)
                      │
     Apple on-device model · Qwen3.5-9B via Ollama · Claude Code (hard tasks)
```

## Ground rules

- **$0 to run.** Local models first; free cloud tiers are optional and off by default.
- **Personal data never touches git.** Memories, profile, voice and logs live in `~/Library/Application Support/Orion/`.
- **Nothing irreversible without asking.** Sends, deletes and purchases always need a confirmation; some are never allowed.
