# Orion: design

**Status:** Draft v2, 2026-12-18. The owner picked approach A (§6). Milestone M0, the benchmark spike, is done: its measured numbers are folded in below, and the full results are in [spikes/m0-bench/RESULTS.md](../../../spikes/m0-bench/RESULTS.md). A builder check followed; the owner's answers and Claude's calls from it are in §14. No product code yet.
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
3. **A Jarvis for the owner's Mac (§15):** it can answer, schedule, automate, touch, read, write or do anything the owner asks, across any app, folder, file or website on the Mac, and about the owner. The original day-one jobs (Mac and music control; calendar, reminders and email; research; Claude Code handoff) are examples, not the limit.
4. **Scheduled automations** set up in plain English ("every weekday at 8, brief me on my calendar").
5. **Memory:** it knows the owner from day one (seeded from a Claude memory export and an "about me" doc). It keeps learning facts, preferences, and how the owner talks, and all of it can be viewed and edited.

## 3. Non-goals for v1

- Other users, other Macs, or App Store distribution.
- Reaching Orion through messaging apps or from a phone.
- Paid APIs of any kind.
- Screen-reading "computer use" as the *first* choice. It's one route in the general toolkit (§15), used when scripting, Shortcuts or an API can't reach the target.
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
- **macOS 27.3 permissions:** for non-assistive apps, Accessibility is now "System & App Protection Override", granted per target app through a multi-step flow. Every permission grant is lost whenever the app's code signature changes. So Orion needs a stable signing identity, a fixed bundle ID (`dev.pujanpatel08.orion`, final) and a fixed install path (`/Applications/Orion.app`). Never use ad-hoc builds.
- **Privacy:** all personal data lives in `~/Library/Application Support/Orion/` and never goes into git.

## 6. Approaches considered (owner picked A on 2026-12-18)

| | A. Swift body + Python brain *(recommended)* | B. All-Swift | C. Build on OpenClaw |
|---|---|---|---|
| What | A native Swift menubar app owns the UI, voice and every macOS permission. A local Python/FastAPI "brain" owns the agent, memory, scheduler and safety rules. The chat window is React. | Everything in one native Swift app, with the brain on Apple's FoundationModels plus Ollama. | Run or fork the open-source OpenClaw assistant (MIT, Node/TS), which already has a menubar app, voice wake, memory files and cron. |
| Good | Plays to the owner's Python and React skills; Python has the best agent, memory and scheduling libraries; macOS permissions stay attached to one stable app; small always-on footprint. | One process, the most Apple-native, nothing extra to run. | The fastest route to something working; proven UX. |
| Bad | Two processes plus a local socket to secure. | All logic in a language the owner doesn't know; loses PydanticAI, APScheduler, dateparser and friends. | 470 published security advisories, including a one-click remote code execution bug and malicious skills that shipped a Mac infostealer. A huge Node codebase. No style learning. Hard to make your own. |

**Picked: A.** C is ruled out by the security record, and it wouldn't be the owner's own project. B is viable but puts everything in the owner's weakest language. OpenClaw stays useful as a source of ideas and MIT-licensed code (its Swabble wake gate, AXorcist, its persona and memory file conventions).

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
| Wake word, day one | Zero-training open-vocabulary keyword spotting (sherpa-onnx KWS-Zipformer, ~4 MB), then the already-loaded STT model double-checks the last 2 s for "Orion" before showing the UI | Swabble (OpenClaw's SpeechAnalyzer transcript gate) | Too noisy to run alone; the ASR double-check is what makes a bare "Orion" safe. Show the popup in a "tentative" state while it checks. **M0:** Parakeet heard "Hey/Okay Orion" as "Ryan" in 2 of 3 synthetic clips, so the double-check must accept "Ryan" at the start of an utterance (or retest vocabulary boosting with "Ryan" as an alias) until it's tested on the owner's voice. The owner says no Ryan comes up regularly, so the alias is a safe stopgap. |
| Wake word, dedicated | A trained "Orion" model: **LiveKit WakeWord** (Apache-2.0, Swift client, ~7 MB, ~1–2% of one core) | openWakeWord + Piper, trained fully offline | LiveKit training needs a free LiveKit Cloud account to generate its training clips. Porcupine is out (free tier ended June 2026). Apple has no custom wake-word API. |
| Speech to text | FluidAudio Parakeet EOU 120M streams live captions; at end of turn, Parakeet Ultra re-decodes with **custom vocabulary** taken from the memory lexicon (names, slang, app names) | Apple SpeechTranscriber | English only. Pre-warm every model at login. **M0:** Ultra's final decode took 34.7 ms median with 2.9% WER on synthetic commands. EOU streaming drops first and last words unless the stream gets ~300 ms of pre-roll and ~800 ms of trailing silence before `finish()` (WER 22% → 13%), so it stays captions-only. |
| End of turn | Silero VAD v6.3 + Smart Turn v3.2. The popup is push-to-talk (release = done). | Silence timeout only | Published turn-end delays are 1–1.6 s untuned, so tune on the owner's own speech. |
| Echo cancellation + interrupting | AVAudioEngine voice processing, with TTS played through the same engine. Stop speaking within ~200 ms and keep only the words actually spoken in history. | LocalVQE neural AEC | Voice processing ducks other apps' audio, so enable it only during conversation. |
| Voice (TTS) | **Gradium Phonon 31m** (Apache-2.0, ~20 ms to first audio, several British male voices) via FluidAudio | Kokoro-82M | AVSpeechSynthesizer as an emergency fallback. Never clone a real actor's voice. **M0:** Phonon's first frame takes 8.2 ms of compute, but the first ~130–180 ms of its audio is silence, so trim it. A whole reply takes 171 ms. Kokoro takes 67 ms warm but stalled 10–12 s on a fresh compile cache. |
| Mic | The built-in mic when the lid is open. With the lid closed on an external display, the display's, a webcam's or a USB mic. Never AirPods or other Bluetooth headsets (opening their mic wrecks playback quality). Pause listening during calls and when the screen is locked. The owner uses all of these setups, plus music on the speakers and talking from across the room (§14). | Hotkey-only mode on battery | The orange mic dot stays on while listening; that's expected. |

Latency targets: wake word → UI ≤ 250 ms (with an earcon), end of speech → first spoken word ≤ 1.0 s. How: models resident and pre-warmed, a static cached prompt prefix, TTS starting at the first clause, a speculative LLM start when Smart Turn says the user is done, and pre-rendered "On it." clips before tool calls.

**M0 measured** (push-to-talk, everything warm, cached prompt prefix): a chat reply via Qwen reaches its first audio frame in 790 ms median (988 ms p95), about 800 ms to audible speech once Phonon's leading silence is trimmed. A tool command via Qwen needs 1845 ms before anything can be said, because Ollama only emits a tool call once it is complete. So fast commands must go through T0, and the "On it." clip plays from the router, not after the LLM.

### 8.2 Brain: tiered routing, free down to the last tier

| Tier | Handles | Model | Cost/latency |
|---|---|---|---|
| T0 | "volume 30", "pause", "open Safari", timers | Rules + embedding match | < 50 ms |
| T1 | Single-intent commands with no dates (music, apps, timers, settings, memory, coding handoff); "is this worth remembering?" | **Apple Foundation Models on-device** (~3B, 8K context). M0: 10/10 on Mac and music, but it got named days wrong and never answered without calling a tool (20 pass / 2 partial / 8 fail of 30) | Free, system-managed RAM. Tool call in 1.26 s median, about 0.5 s with `prewarm()` (one prompt tested) |
| T2 | Conversation, Q&A, anything with dates or email, 1–5 step tool tasks | **Qwen3.5-9B**, thinking off (Ollama `qwen3.5:9b-nvfp4`). M0: best of the three, 27 pass / 1 partial / 2 fail of 30 | Free. 7.3 GB at load. First speakable chunk 746 ms median; complete tool call 1.81 s median (decode-bound at 22.6 tok/s) |
| T3 | Coding, deep research, tasks over ~5 steps, two local failures | **Claude Code headless** (`claude -p --output-format stream-json`) signed in with the owner's own subscription | $0 extra; draws on the plan's normal limits. Async: says "on it", notifies when done. |

- **Runner-up T2, lost the M0 A/B:** gpt-oss-20b scored 23/2/5. It dropped the second call on compound requests, got named days wrong and takes 12.76 GB. Under Ollama it ran on llama.cpp at 34.9 tok/s, not MLX at 42. Not kept.
- **Embeddings:** Qwen3-Embedding-0.6B (Apache-2.0), `num_ctx` capped at 2048 (M0: 0.97 GB and 18.9 ms per query; the server default allocated 4.62 GB), vectors truncated to 512 dimensions. Runner-up: EmbeddingGemma 2 (check its license first).
- **Agent loop:** PydanticAI in the brain. **Tools are exposed over MCP**, so delegated Claude Code runs reuse the same tools (`--strict-mcp-config --mcp-config orion-tools.json`).
- **Ollama settings:** pass `num_ctx` on every request (32768 for Qwen) instead of trusting the server default, and `keep_alive=-1` for the main model. Keep the prompt prefix static: the clock and anything else that changes goes at the end, because one prefix-cache miss cost 1.76 s of prefill on 1.6k tokens. Qwen's cache grew about 0.1 GB per distinct prompt with no cap seen (7.3 → 11.7 GB in M0), so set a limit or reload it periodically. Orion.app runs its **own Ollama server** as a supervised child process, separate from the brain so a brain restart doesn't reload Qwen. It listens on localhost only, on a private port. Its prompt cache lives in Orion's data folder (`OLLAMA_KV_CACHE_DIR`, capped with `OLLAMA_KV_CACHE_DISK_SIZE=2GiB`, `OLLAMA_KV_CACHE_DISK_TTL=24h`), and `OLLAMA_KV_CACHE_POLICY=lean` returns Qwen to its bare 7.1 GB about 30 s after each reply, which ends M0's unbounded growth. `OLLAMA_NOPRUNE=1` keeps Orion's server from pruning the shared model folder. It reuses Ollama.app's binary and the downloaded models and never pulls. If lean's restore-from-disk cost breaks the latency budget, fall back to the balanced policy plus a reload while the owner is idle once Qwen passes about 10 GB.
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
- **Day-one integrations:** Mac and music, calendar and reminders, email (summarize and draft; sending always needs confirmation), web research, and Claude Code handoff.
  - **Calendar and email go through the Mac** (owner's pick): the Google account in System Settings → Internet Accounts, read via EventKit and Mail.app. No Google API.
  - **Music is Spotify** via AppleScript. Playing a song by name needs search, which Spotify's AppleScript lacks, so search goes through Spotify's free Web API. The owner creates the free developer app once, in M3.

### 8.4 Scheduling

- APScheduler 3.11 (stable) in the brain, with a SQLite job store, `coalesce=True`, a ~12 h misfire grace and `max_instances=1`. Plus a wall-clock tick and a wake hook from Swift, because Python's monotonic clock pauses during sleep.
- Plain-English schedules: the LLM fills `{rrule|once|cron, tz, task_prompt, allowed_tools[], delivery: notify|speak|chat}`, which is validated with dateutil/croniter. Orion then confirms with "Every weekday at 8:00 AM, next: Mon, Tue, Wed".
- Unattended jobs may use **only** the tools approved when the job was created. Anything else becomes a notification asking for approval. Nothing runs while the Mac is asleep; missed runs fire once on wake.

### 8.5 Safety (enforced in code, never trusted to the model)

- **Tiers** in `policy.toml`, enforced in the brain and again in the Swift executor:
  - **AUTO:** reading anything, and any change that can be undone (move or rename files, move to Trash, create or edit events, reminders, notes and drafts, open apps and URLs, play music, run read-only shell). Edits to files keep an undo snapshot. (Owner's call, 2026-12-19: "ask only for the big ones".)
  - **CONFIRM:** anything irreversible or that leaves the Mac: emptying Trash or other permanent deletes, sending email, iMessage or any message, posting, purchases, system settings, shell commands that change things outside Orion's folders. High-risk actions also need Touch ID.
  - **NEVER:** passwords or payment details, moving money, sudo, `rm` (it uses Trash instead), changing security settings, editing its own policy, running downloaded code.
- **Taint rule:** once a session has read untrusted content (email, web pages, other people's messages, files in Downloads), every action that changes state requires confirmation. Untrusted text is read by a separate "reader" call that returns only structured fields.
- **Confirmation card:** a plain-language summary, the exact script or command, target app and recipients, a risk badge, and Run / Edit / Cancel. A spoken "yes" counts only for medium risk, and only in push-to-talk turns. With music on the speakers or the owner across the room, a video could say "yes" too.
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
- **Seeding:** Claude memory export (Markdown ZIP), "write out your memories of me verbatim" dumps, an "about me" doc, and an optional 10-minute voice onboarding interview. Everything lands in a **Pending** queue for one-click approval and is treated as data, never as instructions. In M1 that queue is a small native review window. The Memory tab replaces it in M4.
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
  - M0: with a rules-only prompt none of the three models sounded human yet (2.2–3.2 out of 5). Qwen claimed physical actions it can't take ("I'm grabbing you some frozen dumplings…") and invented memories. So M1's persona needs the example exchanges, and the post-filter also catches claimed actions.
- **Prompt layout for speed:**
  - a **static, cached prefix:** persona + style card + profile card + tool schemas;
  - a small **dynamic block:** time, ≤ 6 facts, ≤ 2 episode snippets, open loops.
  - Nothing that changes every turn goes in the prefix.
- **Proactive behavior:** Orion starts reactive. Later it adds a morning briefing and at most 2 check-ins a day, only at natural breaks, never during Focus or meetings, and only from facts with confidence ≥ 0.8.
- **Web search privacy:** every outgoing query passes through a hard scrubber built from the memory's entity list. If too much would be redacted, the search is blocked and Orion asks first. Every outgoing query is logged and visible.

## 9. Milestones (each one leaves a usable assistant)

| # | Milestone | Done when |
|---|---|---|
| M0 | **Benchmark spike** (throwaway). **Done 2026-12-18** | Models pulled; Qwen3.5-9B vs gpt-oss-20b on 30 commands; Phonon/Kokoro/Parakeet latency on this M5; Apple FM tool calls confirmed; numbers in this doc and [RESULTS.md](../../../spikes/m0-bench/RESULTS.md). Still open: a rerun on AC power and on the owner's real voice. |
| M1 | **Skeleton** | Orion.app in the menubar; hotkey popup takes typed questions and streams answers from the brain + Qwen. Chat only: no tools, router or policy engine yet, apart from the clock rule (§13). Persona v1 passes the 30 persona prompts with no banned phrases, claimed physical actions or invented memories, and the owner signs off. Profile seeded from the Claude export and an about-me doc through the review window. Stable signing verified across rebuilds. |
| M2 | **Voice** | Push-to-talk in the popup with the Phonon voice and interruption; then always-on "hey Orion" with the double-check; latency targets measured. |
| M3 | **Hands (general Mac agent, §15)** | The general toolkit: files + Spotlight, AppleScript/JXA from app dictionaries, Shortcuts, Accessibility + screen reading, the browser for websites (e.g. Canvas), app APIs (e.g. Notion), terminal; a discovery map of apps, folders and projects; research with scrubbed search; Claude Code escalation; policy tiers, confirmation cards, undo, audit log. About 1-2 weeks longer than the original M3. |
| M4 | **Learning memory** | App-usage learning (which apps the owner uses, and for what), extraction + reconcile, Memory tab, style card + lexicon, nightly consolidation, 50-question personal recall eval passing. |
| M5 | **Automations + polish** | Plain-English schedules and automations that can target any app, file or website, macOS wake scheduling for due jobs, morning briefing, full React chat window with history, free proactive suggestions with a quiet switch and rate limit, a trained "Orion" wake-word model. |

## 10. Testing

- Brain: pytest, offline by default with a mock LLM for unit tests.
- Evals, re-run after every prompt, model or memory change:
  - 30 real commands for routing and tool accuracy;
  - 50 personal recall questions for memory;
  - 30 persona prompts for voice and cringe.
- Swift: a small XCTest suite for the executor and policy enforcement, plus a signing check script.

## 11. Decisions for the owner (proposed defaults in brackets)

1. **Approach** (§6): picked A on 2026-12-18.
2. **Claude plan**: Pro, Max or Ultra? Max/Ultra also include monthly API credits, which would open a second option. [Use the subscription login either way.]
3. **Calendar/email**: decided, through the Mac (§8.3).
4. **Music**: Spotify (§8.3).
5. **Voice**: British male butler (Phonon "Hugh/Edwin/Alfie") or something else? [Audition 3 voices in M2.]
6. **Wake word training**: free LiveKit Cloud account, or fully offline? [Zero-training first; decide in M5.]
7. **Listening on battery / screen locked** [listen on battery above 20%; pause when locked].
8. **Mirroring level** Off / Light / Strong [Light]; can it tease or swear? [tease yes, swear only if the owner does].
9. **Sensitive memory categories** [off].
10. **Proactivity** [reactive at first; morning briefing in M5; quiet hours 11pm–8am].
11. **Can Orion read Claude Code memory and transcripts** under `~/.claude` to learn the owner's style? [Ask at import time.]
12. **Ollama on the network**: Ollama.app's own server listens on all network interfaces, and the firewall automatically allows signed apps. Orion doesn't use that server (§8.2), and Ollama had no models before M0. [Quit Ollama.app and turn off its launch at login, or turn off "Expose Ollama to the network".]

## 12. Left to the builder

File layout, IPC message schemas, UI styling and animation, the exact hotkey default, the AppleScript template set, the test harness details, and the model prompt wording, all within the rules above.

## 13. Guards M0 asks for (in code, not prompts), and when each lands

- **M1: time questions come from the system clock.** A deterministic rule answers time, date and time-zone questions. Qwen put Tokyo 4 hours off; date arithmetic inside tool arguments was fine.
- **M3: CONFIRM any side effect the owner didn't name.** On a vague inbox question Qwen created a reminder nobody asked for.
- **M3: route by risk of error, not just by speed:** Apple FM only gets single-intent, date-free commands (it got Friday, Thursday and "this weekend" wrong).
- **M1 (Qwen), M2 (voice), M3 (embeddings, first needed for T0 routing): pre-warm every model at login and keep it resident.** First-launch compiles took up to 11.4 s (CTC), 7.9 s (Ultra) and 2.7 s (Phonon); later launches took 15–166 ms. Qwen's first request took 4.6 s.
- **M1: budget memory in code.** Qwen 7.3 GB plus its growing prompt cache, embeddings 0.97 GB, voice models about 0.7 GB by `task_info` (Neural Engine memory may be undercounted).
- **M2: expect Qwen to decode about 18% slower while Orion speaks** (33% in the worst case, while streaming speech-to-text runs flat out).
- **M1: catch claimed physical actions** in the persona post-filter, next to the banned phrases.

## 14. Decided after the builder check (2026-12-18)

Four reviewers (macOS app, Python brain, on-device voice, security and privacy) read this doc as builders. Their questions were settled as follows.

**The owner's answers**

- Calendar and email go through the Mac, not Google's API (§8.3).
- The owner talks to Orion in every setup: lid open with music on the speakers, headphones, lid closed on an external display, and from across the room. M2 has to handle all four: picking the right mic, guarding against false wakes while music plays (duck the music on a tentative wake, stricter double-check), and far-field gain and thresholds.
- English only, so the English-only speech models stand.
- No Ryan comes up regularly, so "hey Ryan" is a safe stopgap wake alias.

**Claude's calls** (the owner can overrule any of them)

1. **M1 is chat only.** Each guard in §13 lands with the milestone that needs it.
2. **Orion runs its own Ollama server** (§8.2). Ollama had no models before M0, so nothing else depends on the shared server.
3. **Signing:** the owner signs into Xcode (Settings → Accounts) with their Apple ID; none was signed in on 2026-12-18. The first `xcodebuild -allowProvisioningUpdates` then creates the Apple Development certificate. Debug builds use their own bundle ID (`dev.pujanpatel08.orion.debug`), so they never touch the real app's permissions. Moving to a paid developer account later would reset every permission once.
4. **Data at rest:** FileVault is on and there's no Time Machine, so no extra database encryption. Orion's data folder stays outside synced folders such as Google Drive.
5. **Threat model:** other software running as the owner is partly in scope. In M1 the per-launch secrets travel over the launch pipe, never in environment variables, and the app and the brain authenticate each other. From M3 the Swift executor enforces a policy built into the signed app (a user-editable file can only tighten it), and the audit log's chain head lives in the login keychain (no keychain access-group entitlement, which would need a 7-day provisioning profile). So a tampered brain can ask but not act.
6. **Seed import (M1):** imported items go straight into the full M4 fact schema with status "pending", so M4 needs no migration. The review window keeps, edits or drops each one. The owner supplies the Claude memory export and an about-me doc; until then the profile is empty.
7. **Persona v1:** Claude drafts the 6–10 example exchanges and the owner edits them. Tease yes, swear only if the owner does (§11 default). The bar is in the M1 row of §9.
8. **A session** ends after 15 minutes without activity; reopening the popup within that time continues it. Sessions scope the taint rule and the two-session evidence rule.
9. **Voice authority:** a spoken "yes" confirms only in push-to-talk turns (§8.5). Wake-word turns confirm with a click or Touch ID.
10. **Wake targets (M2):** at most one false wake a day and at least 9 of 10 wake phrases caught, measured on the owner's own recordings. Recording that tuning set and keeping wake audio are opt-in, kept 30 days, and deletable.
11. **Latency:** 1.0 s is a pass/fail gate for push-to-talk and a goal for hands-free turns.
12. **Claude Code handoff (T3):** Orion never escalates to Claude on its own; it offers. Coding runs work in a git worktree of the named repo, may edit files and run tests, and never push. Orion shows the diff before anything merges. Claude Code's own web search is allowed for coding handoffs only.
13. **Search after taint (M3):** once untrusted content has been read, a web search needs a confirmation that shows the exact query. Changed by the owner on 2026-12-22: a search made only of words they just said doesn't ask.
14. **The Playwright browser profile** stays signed out of every account.

## 15. Jarvis scope (owner, 2026-12-19)

The owner's words: "I want this to be like my Jarvis, so it should be able to answer, schedule, automate, touch, read, write, or do anything I ask it to", reaching "any app on my mac", and any folder, file or website. Named apps in this doc (Canvas, Notion, Spotify, Mail and others) are examples, never a list of what's supported.

**How: one general toolkit, not per-app features.** Every capability (answer, schedule, automate, touch, read, write, do) runs through the same routes, and the router picks the route that reaches the target:
1. Files and folders, with Spotlight (`mdfind`) for search across the disk. Full Disk Access is granted once to Orion.app.
2. AppleScript/JXA for any scriptable app. Orion reads each app's scripting dictionary (sdef) to learn its commands, so new apps need no new code.
3. Shortcuts and the "Ask Orion" App Intent.
4. App and web APIs where they exist (for example Notion's API, or a Canvas calendar feed or token), with keys in the Keychain.
5. Websites through the browser when there's no API.
6. Accessibility and screen reading for anything else.
7. Terminal commands, within the policy tiers.
8. Claude Code for open-ended or many-step jobs.

**Discovery:** Orion keeps a map of installed apps, their scripting dictionaries, key folders, projects (including Claude Code sessions and repos) and, from M4, what the owner uses each app for. It refreshes the map in the background, so "my assignments" or "my projects" resolve without the owner naming the source.

**Owner's answers (2026-12-19):**
- **Autonomy:** "ask only for the big ones" (see the tiers in §8).
- **Proactivity:** "yes, freely". Orion offers heads-ups, suggestions and observations through the day. A quiet switch ("not now", focus or class) pauses it, and a learned rate limit keeps it from nagging.
- **Claude Code:** "use it freely". It escalates whenever that gives a better result, without asking. The menubar shows Claude plan usage, and Orion shifts work to local models as the weekly limit runs low, so it never uses up the owner's plan unnoticed.
- **Mac asleep:** "wake the Mac to run it". Due jobs schedule a macOS wake. On battery with the lid closed they run at next wake, and Orion reports what ran late.

**Limits that stay:** passwords, payment details and verification codes stay with the owner. NEVER-tier actions stay blocked. Text read from files, apps or websites is data, never instructions, so it can't widen what Orion may do. If something has no way in, Orion says so.

