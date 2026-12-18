# Orion: design

**Status:** Draft v0, 2026-12-18. The approach in §6 is recommended but still needs the owner's pick. Nothing is built yet.
**Research behind this doc:** [docs/research/2026-12-18-stack-research.md](../../research/2026-12-18-stack-research.md)

## 1. What Orion is and why

Orion is a personal AI assistant that lives on one MacBook. You talk or type to it. It answers, does things on the Mac, runs scheduled jobs, and gets to know you. The model is Jarvis: a capable right hand with a dry sense of humor. It should talk like a friend, though, and pick up its owner's slang over time. Talking to it should feel like talking to a person, not a bot.

- **Name:** Orion, the hunter of Greek myth and a constellation. In Hindu astronomy his head is the Mrigashira nakshatra and his shoulder star Betelgeuse is Ardra.
- **Wake phrases:** "hey Orion", "ok Orion", and plain "Orion".
- **Vibe (owner's pick):** a blend of Jarvis and a friend. It has Jarvis-level competence and dry wit, stays casual, and mirrors slang lightly.
- **Cost:** $0 to run. Free cloud tiers are optional extras and stay off by default.

## 2. Goals for v1

1. **Three ways in:** a Spotlight-style popup on a global hotkey (type or talk), a full chat window like ChatGPT or Claude, and a menubar icon.
2. **Voice:** an always-on "hey Orion" wake word, a natural voice you can interrupt, and about 1 s from the end of your sentence to its first spoken word.
3. **The owner's day-one jobs:** (a) Mac and music control, (b) calendar, reminders and email, (c) research and answering questions, (d) handing coding work to Claude Code.
4. **Scheduled automations** set up in plain English ("every weekday at 8, brief me on my calendar").
5. **Memory:** it knows the owner from day one (seeded from a Claude memory export and an "about me" doc). It keeps learning facts, preferences, and how the owner talks, and all of it can be viewed and edited.

## 3. Non-goals for v1

- Other users, other Macs, or App Store distribution.
- Reaching Orion through messaging apps or from a phone.
- Paid APIs of any kind.
- Screen-reading "computer use" as a main method. It's a last resort only.
- Non-English speech (unless the owner says otherwise).

## 4. Anti-goals: it fails if any of these happen, even if the features work

- It sounds like a chatbot: assistant-speak, long spoken lectures, forced slang.
- It does something irreversible without asking: sending, deleting, buying.
- It leaks personal data: into git, into web searches, or into free-tier cloud prompts.
- Constant false wake-ups, or a hot fan and a drained battery from always listening.
- Permission whack-a-mole: macOS asking for permissions again after every rebuild.

## 5. Constraints

- **Hardware:** MacBook Pro M5, 24 GB, macOS 27.3. Memory budget: main LLM about 8 GB resident, voice stack about 2 GB, and the rest left for macOS and the owner's apps. Models of 16 GB or more are out.
- **Free and open:** permissive licenses only. No paid Apple Developer account; builds are signed with the free Personal Team.
- **Owner's skills:** strong in Python/FastAPI and React, new to Swift. An AI coding agent writes the Swift, so the Swift layer stays thin and simple (default MainActor isolation, Xcode synchronized folders).
- **macOS 27.3 permissions:** for non-assistive apps, Accessibility is now "System & App Protection Override", granted per target app through a multi-step flow. Every permission grant is lost whenever the app's code signature changes. So Orion needs a stable signing identity, a fixed bundle ID (proposed `dev.pujanpatel08.orion`) and a fixed install path (`/Applications/Orion.app`). Never use ad-hoc builds.
- **Privacy:** all personal data lives in `~/Library/Application Support/Orion/` and never goes into git.

## 6. Approaches considered (owner to pick)

| | A. Swift body + Python brain *(recommended)* | B. All-Swift | C. Build on OpenClaw |
|---|---|---|---|
| What | A native Swift menubar app owns the UI, voice and every macOS permission. A local Python/FastAPI "brain" owns the agent, memory, scheduler and safety rules. The chat window is React. | Everything in one native Swift app, with the brain on Apple's FoundationModels plus Ollama. | Run or fork the open-source OpenClaw assistant (MIT, Node/TS), which already has a menubar app, voice wake, memory files and cron. |
| Good | Plays to the owner's Python and React skills; Python has the best agent, memory and scheduling libraries; macOS permissions stay attached to one stable app; small always-on footprint. | One process, the most Apple-native, nothing extra to run. | The fastest route to something working; proven UX. |
| Bad | Two processes plus a local socket to secure. | All logic in a language the owner doesn't know; loses PydanticAI, APScheduler, dateparser and friends. | 470 published security advisories, including a one-click remote code execution bug and malicious skills that shipped a Mac infostealer. A huge Node codebase. No style learning. Hard to make your own. |

**Recommendation: A.** C is ruled out by the security record, and it wouldn't be the owner's own project. B is viable but puts everything in the owner's weakest language. OpenClaw stays useful as a source of ideas and MIT-licensed code (its Swabble wake gate, AXorcist, its persona and memory file conventions).

## 7. Architecture (Approach A)

```
┌──────────────────────── Orion.app (Swift 6, menubar agent) ─────────────────────────┐
│ Hotkey popup (NSPanel)  ·  Menubar  ·  Chat window (WKWebView hosting the React UI)  │
│ Voice: mic → wake word → VAD/turn end → STT (Parakeet) ··· TTS (Phonon) → speaker    │
│ Executor: native APIs · AppleScript templates · Shortcuts · shell allowlist · AX     │
│ Confirmation cards · Touch ID · sleep/wake hooks · supervises the brain              │
└───────────────▲───────── JSON-RPC 2.0 over one local WebSocket (per-launch token) ──┘
                │
┌───────────────┴──────────── brain (Python 3.14, uv, FastAPI) ───────────────────────┐
│ Router · Agent loop (PydanticAI) · Tools (MCP) · Policy engine · Audit log           │
│ Memory core (SQLite + FTS5 + sqlite-vec) · Style card + lexicon                      │
│ Scheduler (APScheduler, SQLite job store) · Web search + PII scrubber                │
└──────▲────────────────────────────────▲─────────────────────────────────▲───────────┘
       │                                │                                 │
 Ollama: Qwen3.5-9B,             Apple Foundation Models            Claude Code CLI
 Qwen3-Embedding-0.6B            (on-device, system-managed)        (owner's subscription)
```

- **Only Orion.app touches macOS-protected things:** mic, speech, Accessibility, Apple Events, screen, Calendar/Reminders/Contacts. The brain asks the app to act and never acts itself. This keeps permission prompts tied to one stable app (OpenClaw uses the same pattern).
- **The brain is a child process of the app,** bound to 127.0.0.1 on a random port with a per-launch bearer token and an Origin check. The app restarts it if it crashes.
- **Data:** `~/Library/Application Support/Orion/` holds `orion.sqlite` (conversations, memory, schedules, audit), `policy.toml`, `scripts/` (vetted AppleScript templates) and `brain/.venv`. Logs go to `~/Library/Logs/Orion/`. Any optional API keys go in the Keychain.
- **Launch at login** via `SMAppService.mainApp`. Scheduled jobs run whenever the menubar app is running, and Orion warns on Quit. A separate LaunchAgent core can come later if needed.

## 8. Components

### 8.1 Voice (native Swift, almost all on the Neural Engine so the GPU stays free for the LLM)

| Piece | Pick | Runner-up | Notes |
|---|---|---|---|
| Wake word, day one | Zero-training open-vocabulary keyword spotting (sherpa-onnx KWS-Zipformer, ~4 MB), then the already-loaded STT model double-checks the last 2 s for "Orion" before showing the UI | Swabble (OpenClaw's SpeechAnalyzer transcript gate) | Too noisy to run alone; the ASR double-check is what makes a bare "Orion" safe. Show the popup in a "tentative" state while it checks. |
| Wake word, dedicated | A trained "Orion" model: **LiveKit WakeWord** (Apache-2.0, Swift client, ~7 MB, ~1–2% of one core) | openWakeWord + Piper, trained fully offline | LiveKit training needs a free LiveKit Cloud account to generate its training clips. Porcupine is out (free tier ended June 2026). Apple has no custom wake-word API. |
| Speech to text | FluidAudio Parakeet EOU 120M streams live captions; at end of turn, Parakeet Ultra re-decodes with **custom vocabulary** taken from the memory lexicon (names, slang, app names) | Apple SpeechTranscriber | English only. Pre-warm every model at login. |
| End of turn | Silero VAD v6.3 + Smart Turn v3.2. The popup is push-to-talk (release = done). | Silence timeout only | Published turn-end delays are 1–1.6 s untuned, so tune on the owner's own speech. |
| Echo cancellation + interrupting | AVAudioEngine voice processing, with TTS played through the same engine. Stop speaking within ~200 ms and keep only the words actually spoken in history. | LocalVQE neural AEC | Voice processing ducks other apps' audio, so enable it only during conversation. |
| Voice (TTS) | **Gradium Phonon 31m** (Apache-2.0, ~20 ms to first audio, several British male voices) via FluidAudio | Kokoro-82M | AVSpeechSynthesizer as an emergency fallback. Never clone a real actor's voice. |
| Mic | Pin to the built-in mic, never AirPods (opening the AirPods mic wrecks playback quality). Pause listening during calls and when the screen is locked. | Hotkey-only mode on battery | The orange mic dot stays on while listening; that's expected. |

Latency targets: wake word → UI ≤ 250 ms (with an earcon), end of speech → first spoken word ≤ 1.0 s. How: models resident and pre-warmed, a static cached prompt prefix, TTS starting at the first clause, a speculative LLM start when Smart Turn says the user is done, and pre-rendered "On it." clips before tool calls.

### 8.2 Brain: tiered routing, free down to the last tier

| Tier | Handles | Model | Cost/latency |
|---|---|---|---|
| T0 | "volume 30", "pause", "open Safari", timers | Rules + embedding match | < 50 ms |
| T1 | Intent + slots, simple commands, "is this worth remembering?" | **Apple Foundation Models on-device** (~3B, 8K context; ~0.8 s for a full tool turn, measured on this Mac) | Free, system-managed RAM |
| T2 | Conversation, Q&A, 1–5 step tool tasks | **Qwen3.5-9B**, thinking off (Ollama `qwen3.5:9b-nvfp4`, ~7 GB) | Free; ~1 s to first sentence (estimate) |
| T3 | Coding, deep research, tasks over ~5 steps, two local failures | **Claude Code headless** (`claude -p --output-format stream-json`) signed in with the owner's own subscription | $0 extra; draws on the plan's normal limits. Async: says "on it", notifies when done. |

- **Runner-up T2:** gpt-oss-20b (MLX, ~12 GB, 42 tok/s on this chip). Milestone M0 A/B tests both on 30 of the owner's real commands.
- **Embeddings:** Qwen3-Embedding-0.6B (Apache-2.0), `num_ctx` capped at 2048 (the default pre-allocates ~5.8 GB), vectors truncated to 512 dimensions. Runner-up: EmbeddingGemma 2 (check its license first).
- **Agent loop:** PydanticAI in the brain. **Tools are exposed over MCP**, so delegated Claude Code runs reuse the same tools (`--strict-mcp-config --mcp-config orion-tools.json`).
- **Ollama settings:** `OLLAMA_CONTEXT_LENGTH=32768` (on this Mac it otherwise defaults to 4K and silently truncates), and `keep_alive=-1` for the main model.
- **Claude Code rules:** never `--bare` (that path needs an API key). Use a dedicated working directory, `--strict-mcp-config`, and limited `--setting-sources` so the owner's own hooks and plugins don't load. For your own use only, never shared or proxied. Scheduled jobs use `claude setup-token`.
- **Free cloud tiers** (Groq ~100 requests/day; Gemini free tier trains on your data): off by default, and only ever for non-personal requests.

### 8.3 App shell and hands

- **Shell:** native SwiftUI + AppKit. MenuBarExtra (+ MenuBarExtraAccess). A non-activating floating NSPanel for the popup (override `canBecomeKey`, join all Spaces including full-screen ones). Global hotkey via `sindresorhus/KeyboardShortcuts` using a Cmd or Ctrl combo; Option-only combos are restricted. The chat window is a SwiftUI window hosting the React chat UI, which the brain serves. The popup is fully native.
- **Signing:** Xcode automatic signing with the free Personal Team "Apple Development" cert, a fixed bundle ID, and always installed at `/Applications/Orion.app`. Built via `xcodebuild -allowProvisioningUpdates`. No capabilities that embed a provisioning profile (so the 7-day expiry never bites). Hardened runtime with the audio-input and apple-events entitlements. No sandbox, no notarization. A build check verifies that `codesign -d -r-` hasn't changed. The cert must be renewed about once a year.
- **The hands ladder,** using the first rung that works:
  1. Native APIs in Swift: EventKit (calendar, reminders), NSWorkspace, FileManager (trash, never delete), notifications, media keys.
  2. AppleScript from a vetted template library, seeded from the MIT `macos-automator-mcp` knowledge base. Mail, Calendar, Reminders, Notes, Messages, Music, Safari, Finder, System Events and Chrome are all still scriptable on 27.3.
  3. Shortcuts (`shortcuts run`) plus an "Ask Orion" App Intent, so Siri, Spotlight and Shortcuts automations can trigger Orion.
  4. Shell commands from an allowlist.
  5. Accessibility clicking and typing, scoped per app (AXorcist / PeekabooAutomationKit, MIT).
  6. Screenshot + vision, last resort only (Apple FM image input or `qwen3-vl:8b`).
  7. Browser: Playwright MCP with its own dedicated profile.
- **Day-one integrations:** Mac and music, calendar and reminders, email (summarize and draft; sending always needs confirmation), web research, and Claude Code handoff. Google vs Apple services and Spotify vs Apple Music are for the owner to confirm (§11).

### 8.4 Scheduling

- APScheduler 3.11 (stable) in the brain, with a SQLite job store, `coalesce=True`, a ~12 h misfire grace and `max_instances=1`. Plus a wall-clock tick and a wake hook from Swift, because Python's monotonic clock pauses during sleep.
- Plain-English schedules: the LLM fills `{rrule|once|cron, tz, task_prompt, allowed_tools[], delivery: notify|speak|chat}`, which is validated with dateutil/croniter. Orion then confirms with "Every weekday at 8:00 AM, next: Mon, Tue, Wed".
- Unattended jobs may use **only** the tools approved when the job was created. Anything else becomes a notification asking for approval. Nothing runs while the Mac is asleep; missed runs fire once on wake.

### 8.5 Safety (enforced in code, never trusted to the model)

- **Tiers** in `policy.toml`, enforced in the brain and again in the Swift executor:
  - **AUTO:** read-only or reversible actions (read the calendar, search allowed folders, open allowlisted apps and URLs, play music).
  - **CONFIRM:** any change or outbound message (send email or iMessage, edit events or files, non-allowlisted shell, Accessibility clicks, settings). High-risk actions also need Touch ID.
  - **NEVER:** passwords or payment details, moving money, sudo, `rm` (it uses Trash instead), changing security settings, editing its own policy, running downloaded code.
- **Taint rule:** once a session has read untrusted content (email, web pages, other people's messages, files in Downloads), every action that changes state requires confirmation. Untrusted text is read by a separate "reader" call that returns only structured fields.
- **Confirmation card:** a plain-language summary, the exact script or command, target app and recipients, a risk badge, and Run / Edit / Cancel. A spoken "yes" counts only for medium risk.
- **Undo journal:** stores the inverse of each action. **Audit log:** append-only and hash-chained. **Kill switch:** a hotkey plus "Pause automations" in the menubar.

### 8.6 Memory and personality

- **Memory core:** about 1K lines of Python on one SQLite file (WAL mode). It holds:
  - a **profile card** of ≤ 800 tokens, always in the prompt;
  - **facts**, each with confidence, an evidence quote, source, validity dates, superseded history, and a pinned flag;
  - **episodes:** daily digests and open loops;
  - **raw messages** with full-text search;
  - the **style card and lexicon**;
  - a **memory event log** recording every change and who made it.
- **Retrieval:** sqlite-vec plus FTS5, merged with reciprocal rank fusion and boosted by entity and recency, in under 50 ms. mem0 OSS is the fallback and the evaluation baseline. Letta and Graphiti are too heavy or brittle for a small local model.
- **Learning:**
  - **Extraction:** a background job reads **the owner's turns only** while the owner is idle, reusing the already-loaded model (no second LLM) with JSON-schema output.
  - **Reconcile:** each candidate is labeled NEW, REINFORCE, SUPERSEDE (the old fact is kept as history) or ASK (a one-line "quick question" to the owner).
  - **Precedence:** pinned or user-edited facts are never overwritten. An inferred fact needs evidence from two separate sessions before it enters the profile.
  - **Sensitive topics** (health, finances, religion, politics, etc.) are off by default.
- **Nightly consolidation** (on AC power): merge duplicates, write the daily digest, regenerate the profile and style cards, and archive (never delete) stale facts. Weekly, Orion shows a "here's what I learned about you" diff.
- **Seeding:** Claude memory export (Markdown ZIP), "write out your memories of me verbatim" dumps, an "about me" doc, and an optional 10-minute voice onboarding interview. Everything lands in a **Pending** queue for one-click approval and is treated as data, never as instructions.
- **Memory tab:**
  - browse by category, with edit, pin, delete, "outdated" and "never remember this topic";
  - change history and Markdown/JSON export;
  - an incognito mode;
  - "recalled 2 memories" chips in chat;
  - voice commands: "what do you know about me?", "forget that".
- **How the owner talks:**
  - no-LLM metrics (length, casing, emoji, profanity rate);
  - a lexicon miner that keeps the owner's distinctive phrases (seen ≥ 3 times on ≥ 2 days, typed text weighted above transcripts);
  - a weekly plain-English style card of ≤ 150 tokens;
  - 3–5 approved example replies.
- **Mirroring guardrails:** mirroring is visible and capped. Default level is "Light"; changes are smoothed; at most one slang item per reply; it never copies insults. Hidden, unlimited mimicry measurably backfires.
- **Persona:** a ≤ 400-token set of concrete rules plus 6–10 example exchanges.
  - Spoken replies are 1–2 sentences unless the owner asks for more.
  - It commits to positions, says "I don't know" plainly, and pushes back when the owner is wrong.
  - At most one quip every ~5 turns, and never during errors or bad news.
  - Banned phrases are stripped by a post-filter: "Certainly!", "Great question", "I'd be happy to", "As an AI", "I hope this helps", and similar.
- **Prompt layout for speed:**
  - a **static, cached prefix:** persona + style card + profile card + tool schemas;
  - a small **dynamic block:** time, ≤ 6 facts, ≤ 2 episode snippets, open loops.
  - Nothing that changes every turn goes in the prefix.
- **Proactive behavior:** Orion starts reactive. Later it adds a morning briefing and at most 2 check-ins a day, only at natural breaks, never during Focus or meetings, and only from facts with confidence ≥ 0.8.
- **Web search privacy:** every outgoing query passes through a hard scrubber built from the memory's entity list. If too much would be redacted, the search is blocked and Orion asks first. Every outgoing query is logged and visible.

## 9. Milestones (each one leaves a usable assistant)

| # | Milestone | Done when |
|---|---|---|
| M0 | **Benchmark spike** (throwaway) | Models pulled; Qwen3.5-9B vs gpt-oss-20b on 30 real commands; Phonon/Kokoro/Parakeet latency on this M5; Apple FM tool call confirmed; numbers written into this doc. |
| M1 | **Skeleton** | Orion.app in the menubar; hotkey popup takes typed questions and streams answers from the brain + Qwen; persona v1; profile seeded from the Claude export. Stable signing verified across rebuilds. |
| M2 | **Voice** | Push-to-talk in the popup with the Phonon voice and interruption; then always-on "hey Orion" with the double-check; latency targets measured. |
| M3 | **Hands** | Mac + music, calendar/reminders, email (summarize/draft, send with confirmation), research with scrubbed search, Claude Code handoff; policy tiers, confirmation cards, undo, audit log. |
| M4 | **Learning memory** | Extraction + reconcile, Memory tab, style card + lexicon, nightly consolidation, 50-question personal recall eval passing. |
| M5 | **Automations + polish** | Plain-English schedules, morning briefing, full React chat window with history, proactive check-ins, a trained "Orion" wake-word model. |

## 10. Testing

- Brain: pytest, offline by default with a mock LLM for unit tests.
- Evals, re-run after every prompt, model or memory change:
  - 30 real commands for routing and tool accuracy;
  - 50 personal recall questions for memory;
  - 30 persona prompts for voice and cringe.
- Swift: a small XCTest suite for the executor and policy enforcement, plus a signing check script.

## 11. Decisions for the owner (proposed defaults in brackets)

1. **Approach** (§6) [A].
2. **Claude plan**: Pro, Max or Ultra? Max/Ultra also include monthly API credits, which would open a second option. [Use the subscription login either way.]
3. **Calendar/email**: Google (Gmail and Google Calendar) or Apple Calendar/Mail? [Apple apps with the Google account added to macOS, so AppleScript/EventKit work and no Google API setup is needed.]
4. **Music**: Spotify or Apple Music? [Spotify via AppleScript.]
5. **Voice**: British male butler (Phonon "Hugh/Edwin/Alfie") or something else? [Audition 3 voices in M2.]
6. **Wake word training**: free LiveKit Cloud account, or fully offline? [Zero-training first; decide in M5.]
7. **Listening on battery / screen locked** [listen on battery above 20%; pause when locked].
8. **Mirroring level** Off / Light / Strong [Light]; can it tease or swear? [tease yes, swear only if the owner does].
9. **Sensitive memory categories** [off].
10. **Proactivity** [reactive at first; morning briefing in M5; quiet hours 11pm–8am].
11. **Can Orion read Claude Code memory and transcripts** under `~/.claude` to learn the owner's style? [Ask at import time.]

## 12. Left to the builder

File layout, IPC message schemas, UI styling and animation, the exact hotkey default, the AppleScript template set, the test harness details, and the model prompt wording, all within the rules above.
