# M3 "Hands", slice 1: everyday Mac actions, safely: design

Date: 2026-12-21. Parent spec: `2026-12-18-orion-design.md` (goal 3, §8.2 tiers, §8.3 hands ladder,
§8.5 safety, §9 M3, §13 guards, §14 items 5, 9 and 13, §15 Jarvis scope).
Follows: `2026-12-21-wake-word-design.md` (wake word and voice latency, built and installed).

## Why

Orion can talk but can't do anything. The owner wants "Jarvis level": ask, by voice or text, and
the Mac does it. M3 in the parent spec is the whole general toolkit (files, AppleScript from app
dictionaries, Shortcuts, Accessibility, browser, app APIs, terminal, discovery, research, Claude
Code). That is several weeks. This slice builds the spine every later slice reuses (tool-calling
loop, policy engine in both processes, confirmation card, audit log, undo) and hangs on it the
everyday actions the owner will use daily, so the build that ships is already clearly more useful.

## Goals

1. Ask "open Spotify", "pause the music", "volume 30", "find my resume PDF", "remind me to call
   the dentist tomorrow at 10", "what's on my calendar Friday", "set a timer for 12 minutes",
   "copy that link to my clipboard", by voice or typing, and it happens.
2. Fast commands ("volume 30", "pause", "next", "open Safari", "mute", "timer 5 minutes",
   "undo that") skip the model: a rule router (T0, parent §8.2) runs them in well under 100 ms
   of brain time, so a voice command feels instant.
3. Everything else goes through Qwen's tool calling (T2) with a small typed tool registry.
4. The policy engine decides AUTO / CONFIRM / NEVER **in code**, in the brain and again in the
   Swift executor. The executor is the authority: a tampered or confused brain can ask, never act
   (parent §14 item 5).
5. A side effect the owner didn't name is CONFIRMed (parent §13). So is any side effect after the
   session read untrusted content (taint rule, §8.5).
6. A confirmation card in the popup and chat window with Run / Cancel. In push-to-talk turns a
   spoken "yes" or "no" also answers it; in wake-word and typed turns only a click does
   (parent §14 item 9).
7. An append-only, hash-chained audit log of every action asked for, decided and run, in
   `~/Library/Application Support/Orion/audit/`.
8. "Undo that" reverses the last undoable action (a created reminder or event, a clipboard
   write, a volume change).
9. A measured eval: 40 real commands, run offline with a scripted model in `pytest` and live
   against Qwen, with a pass bar (see Acceptance).

## Non-goals (this slice; listed as later slices below)

- Browser automation, Accessibility clicking or screen reading, Notion or other app APIs,
  terminal or shell commands, Claude Code escalation, the discovery map of apps and folders,
  web research with the PII scrubber, Shortcuts and the "Ask Orion" App Intent, Mail, Messages.
- Editing or deleting existing events or reminders (only Orion's own, via undo). Events with
  invitees (that sends mail: CONFIRM territory, later).
- Playing a named song (needs Spotify's Web API, parent §8.3). Slice 1 does play, pause, next,
  previous and "what's playing".
- Touch ID for high-risk actions. Nothing in slice 1 is high risk.
- A user-editable `policy.toml`. Slice 1's policy is built into the signed app and the brain;
  the user file that can only tighten it comes with the terminal slice, where it matters.
- Apple Foundation Models (T1). T0 rules plus Qwen cover slice 1; T1 adds a third path to test.
- The "Edit" button on the confirmation card (parent §8.5). Run / Cancel only.

## Anti-goals

- Never run an irreversible or outward action without the owner's yes.
- Never run a NEVER action, whatever the model, a file, the clipboard or a calendar note says.
- Never call a TCC-protected API from Python (CLAUDE.md). The brain only asks the app.
- A spoken "yes" never confirms anything in a wake-word turn (a video could say it).
- Orion never claims it did something it didn't. The claimed-action filter stays; it now lets
  a claim through only when a tool really ran and succeeded in that turn.
- No new network service, no cloud call, no new Python dependency. Personal data stays in
  `~/Library/Application Support/Orion/`, never in the repo; the eval set uses made-up names.
- No permission prompt the owner can't explain: each prompt appears the first time the
  matching action is used, with a clear usage string, never at launch.

## Approaches considered

- **A. Ollama native tool calling, a hand-written registry and agent loop in the brain, actions
  run by a Swift executor over the existing WebSocket (picked).** Ollama's `/api/chat` takes a
  `tools` list and returns `message.tool_calls`; M0 measured Qwen at 27/1/2 of 30 with exactly
  this. The loop is ~150 lines and fits `ChatService`'s streaming, cancellation and post-filter.
  No new dependency.
- B. PydanticAI agent loop with tools over MCP (the parent spec's eventual plan, §8.2). Right for
  the Claude Code slice, where the same tools must be shared with `claude -p`. Now it would add
  two dependencies and an MCP server before anything needs them, and PydanticAI's streaming
  would replace the tested `ChatService` path. The registry in A is shaped so its JSON schemas
  can be served over MCP later without change.
- C. Apple Foundation Models tool calling in Swift. M0: 20/2/8, wrong named days, never answers
  without a tool. Not for anything with dates (§13).

## Design

### The shape of a turn

```
owner ─► app (chat.send {text, session_id, origin})
             │
             ▼
brain: T0 router ──match──► one ToolCall ─┐
        │ no match                         │
        ▼                                  │
     Qwen with tools ─► tool_calls ────────┤
        ▲                                  ▼
        │                     brain policy: NEVER → refuse; AUTO/CONFIRM decided
        │                                  │
        │                    notify action.run {call_id, tool, args, tier, why}
        │                                  ▼
        │            app executor: own policy (can only raise the tier)
        │                 CONFIRM → card (+ spoken yes/no in push-to-talk turns)
        │                 run via native API / AppleScript template
        │                 audit log + undo journal
        │                                  │
        └──── tool result ◄── app calls action.result {call_id, ok, result|error}
        │
        ▼
     Qwen writes the reply (streamed, post-filtered) ─► chat.delta / chat.done
```

T0 turns don't go back to Qwen: the reply is a fixed short template ("Volume 30.", "Paused.",
"Timer set for 5 minutes.", "Undone: the reminder is gone.").

### Tool registry (brain, `tools/registry.py`)

Each tool is a `ToolSpec`: `name`, one-line `description`, a JSON schema for its arguments
(validated by pydantic in the brain and by `Codable` in Swift), a base `tier`, `side_effect`
(does it change state), `taints` (does its result contain text someone else wrote), and the
`named_args` the "did the owner name it" check looks at. The tool list sent to Ollama is built
once, sorted by name, and never changes while the brain runs, so it stays inside the cached
prefix (CLAUDE.md, M0's 1.76 s miss).

| Tool | What | Tier | Side effect | Taints | Undo | Route in the app | macOS prompt |
|---|---|---|---|---|---|---|---|
| `open_app` | launch or bring an app to the front | AUTO | yes | no | none (opening is harmless) | `NSWorkspace.openApplication` | none |
| `quit_app` | polite quit (the app asks to save) | AUTO if named, else CONFIRM | yes | no | none | `NSRunningApplication.terminate()`, never `forceTerminate` | none |
| `open_url` | open an `http(s)` URL in the default browser | AUTO | yes | no | none | `NSWorkspace.open` | none |
| `find_files` | Spotlight search by name/kind/date, top 10 | AUTO | no | yes (file names) | n/a | `NSMetadataQuery`, scoped to the home folder | none |
| `open_file` | open a found document in its default app | AUTO | yes | no | none | `NSWorkspace.open`; refuses executables | none (some folders may ask once, see Permissions) |
| `reveal_file` | show a file in Finder | AUTO | yes | no | none | `NSWorkspace.activateFileViewerSelecting` | none |
| `set_volume` | output volume 0–100 or mute/unmute | AUTO | yes | no | restore the previous level | CoreAudio virtual main volume | none |
| `media` | play, pause, next, previous, now playing | AUTO | yes (no for now playing) | no | none | AppleScript templates for Spotify or Music | Automation, per app |
| `set_timer` | timer for N seconds, with a label | AUTO | yes | no | cancel it | in-app timer; chime + spoken line when done | none |
| `list_timers` / `cancel_timer` | | AUTO | cancel: yes | no | n/a | in-app | none |
| `clipboard_read` | read the clipboard as text | AUTO | no | **yes** | n/a | `NSPasteboard` | possibly the pasteboard privacy alert |
| `clipboard_write` | put text on the clipboard | AUTO | yes | no | restore the previous text | `NSPasteboard` | none |
| `list_reminders` | open reminders, optionally one list or due before a date | AUTO | no | yes (shared lists) | n/a | EventKit | Reminders |
| `create_reminder` | title, optional due date/time, optional list | AUTO | yes | no | delete it | EventKit | Reminders |
| `list_events` | events in a date range | AUTO | no | yes (other people's invites) | n/a | EventKit | Calendars |
| `create_event` | title, start, end or duration, optional calendar and location; **no invitees** | AUTO | yes | no | delete it | EventKit | Calendars |
| `undo_last` | reverse the newest undoable action of this session | AUTO | yes | no | n/a | undo journal | none |

Dropped from the brief, and why:
- **Alarms** at a clock time: the Clock app has no API on macOS. A timer covers "in 20 minutes";
  "at 7 am" becomes a reminder with a due time (it notifies through Reminders).
- **Switch app** is `open_app` (it brings a running app forward).
- **Notifications** for timers: Orion's own chime and spoken line need no permission;
  `UNUserNotificationCenter` would add a prompt for little gain. Timers are lost if Orion quits;
  `list_timers` is empty after a relaunch and Orion says so.

NEVER, in both processes, whatever the arguments: anything outside this table, `open_file` on an
executable or bundle (`.app`, `.command`, `.sh`, `.tool`, `.pkg`, `.dmg`, `.workflow`, `.scpt`,
`.terminal`, `.webloc`, or any file with the executable bit), `open_url` with a scheme other than
`http`/`https`, `quit_app` on Orion itself, Finder, `loginwindow`, `Dock` or `SystemUIServer`.
The model can't reach a NEVER action through T0 either.

### Policy engine (brain `policy.py`, app `Hands/ActionPolicy.swift`)

The decision, the same in both places:

1. Unknown tool, invalid arguments or a NEVER rule → **NEVER**. The brain doesn't send it; it
   returns a tool error to the model ("not allowed") and Orion tells the owner it can't do that.
2. Base tier from the table.
3. **Not named → CONFIRM** (§13 guard). A side-effect call is "named" when the owner's own words
   in this turn (not the model's) contain each of the tool's `named_args` (normalised, case and
   punctuation folded, simple plural/possessive folding), and contain an action word of the tool
   (`open|launch|start|switch`, `quit|close`, `remind|reminder`, `add|create|schedule|put|book`,
   `copy|clipboard`, `timer`, `volume|louder|quieter|mute|unmute`, `play|pause|next|skip|previous`,
   `undo`). A reminder nobody asked for (M0's inbox case) fails both and is CONFIRMed. A reminder
   whose title the model paraphrased slightly ("call the dentist" from "remind me to ring the
   dentist") fails the title check and is CONFIRMed: annoying at worst, never silent. The eval
   measures how often that happens.
4. **Tainted session → CONFIRM** for every side effect (§8.5). A session is tainted once a tool
   that `taints` has returned anything non-empty in it. It lasts for the session (15 minutes idle,
   §14 item 8).
5. A brain-side tier can only be raised by the app, never lowered. The app recomputes 1–3 itself
   from its own built-in table and the owner text it sent (it keeps the text of the active turn),
   takes `max(app tier, brain tier)`, and treats the brain's `tainted` flag as a raise only.

The brain sends the tier, the reason (`"named"`, `"not named"`, `"tainted"`) and a plain-language
summary it builds from a template per tool (never model text), for the card.

### The bridge: brain asks, app acts

Today the brain only sends notifications and the app only calls the brain. Slice 1 adds:

- brain → app notification `action.run {call_id, request_id, tool, args, tier, reason, summary}`.
- app → brain method `action.result {call_id, ok, result?, error?, undo_id?}`. The brain resolves
  a future per `call_id`. A missing answer after 90 s (covers a 60 s card) is an error result
  `"timed out"`. `chat.cancel` and a new `chat.send` cancel open calls: the app drops their cards.
- brain → app notification `action.cancel {call_id}`.
- `chat.send` gains `origin: "typed" | "push_to_talk" | "wake"` (default `"typed"`), so the brain
  logs it and the app knows which turns may confirm by voice. `VoiceController` already knows
  which one it is; `ChatStore.TurnOrigin` splits `.voice` into `.pushToTalk` and `.wake`.

### Agent loop (brain `agent.py`, called from `ChatService._run`)

1. Clock rule (unchanged), then the T0 router. A T0 match becomes one tool call through the same
   policy and bridge; its reply is the T0 template, and the turn ends.
2. Otherwise Qwen gets the static prefix (persona, examples, profile card, plus a short fixed
   "Tools" rules section), the history, the owner text, the dynamic tail, and `tools=[…]`.
   `num_ctx` 32768, `think: false`, `keep_alive: -1` as today.
3. `stream_chat` now yields `Delta`, `ToolCalls` and `Done`. Text deltas go through the
   `SentenceFilter` as today. If the stream ends with tool calls, each runs in order (policy →
   bridge → result). Results go back as `role: "tool"` messages (`{"ok":true,...}` JSON, results
   from tainting tools wrapped as `{"untrusted_data": …}` so the model treats them as data),
   and Qwen is called again.
4. At most 4 tool rounds and 6 tool calls a turn. Past that, Orion says it stopped and why.
5. The post-filter's claimed-action check gets `actions_done`: the summaries of tools that ran
   and succeeded in this turn. A sentence claiming an action passes only if it matches one of
   them; "I've set a reminder" with no tool call is still dropped.
6. Before the first tool call of a voice turn the brain sends a short "On it." delta when Qwen
   has produced no text, so the owner hears something within the tool-call latency (M0: 1.8 s).
7. History stores the owner text, the final reply and one compact line per action
   (`[action] create_reminder ok: "Call the dentist", due Tue 10:00`), so follow-ups like
   "move it to 11" have context (moving is still a later slice; Orion says so).

### T0 router (brain `router.py`)

Pure regex rules on the normalised owner text; a match needs the whole utterance to be the
command (after a wake phrase and "please"), so "I paused the music earlier" never matches.

| Pattern (examples) | Call |
|---|---|
| "volume 30", "set volume to 30%", "volume up/down" (±10) | `set_volume` |
| "mute", "unmute" | `set_volume {mute}` |
| "pause", "play", "resume", "next", "skip", "previous", "what's playing" | `media` |
| "open X", "launch X", "switch to X" (X up to 4 words, no "file"/"folder"/URL) | `open_app` |
| "quit X", "close X" | `quit_app` |
| "timer N seconds/minutes/hours [for X]", "N minute timer" | `set_timer` |
| "cancel the timer", "how long is left" | `cancel_timer` / `list_timers` |
| "undo", "undo that" | `undo_last` |

Anything else goes to Qwen. T0 replies are fixed strings, which also keeps the persona clean.

### Swift executor (app `Hands/`)

- `ActionRequest` / `ActionResult` (`Codable`), decoded from `action.run`.
- `ActionPolicy`: the built-in table and rules above; pure, `nonisolated`, unit-tested from the
  same case table as the brain (a JSON fixture in `app/OrionTests/Fixtures/policy_cases.json`,
  generated from the brain's tests).
- `Executor`: receives requests, applies the policy, asks `ConfirmationCenter` when needed, runs
  the matching `Action` (one small file per tool group), writes the audit entry and undo record,
  and calls `action.result`. One action at a time; a new turn cancels the queue.
- `Pause actions` in the menubar (kill switch, §8.5): while on, every request returns
  `"Actions are paused"` and is audited as refused.
- Action groups: `AppActions` (open/quit/URL/file/reveal), `SpotlightSearch`, `VolumeControl`,
  `MediaControl` (vetted AppleScript templates; arguments are never interpolated into script
  text, only one of five fixed verbs is chosen), `Timers`, `ClipboardActions`, `RemindersStore` and
  `CalendarStore` behind an `EventStoring` protocol (EventKit in the app, a fake in tests and in
  the Debug build's live checks).
- Media target: whichever of Spotify or Music is playing; if neither is, whichever is running;
  else Spotify (the owner's pick, parent §8.3). The AppleScript runs on a background
  `NSAppleScript` queue with a 5 s timeout so a first-time Automation prompt can't wedge the UI.

### Confirmation card

- In the popup and the chat window, under the streaming reply: the summary ("Quit Xcode"),
  the target (app name, list or calendar, file path), the reason in plain words ("You didn't ask
  for this one" / "This conversation read text from your calendar"), and **Run** / **Cancel**.
  Return runs and Escape cancels while the card has focus.
- Push-to-talk turns: Orion speaks "Want me to quit Xcode? Hold the key and say yes or no."
  The next push-to-talk transcript is matched by a strict `YesNoRule` (whole utterance:
  yes/yeah/yep/sure/do it/go ahead/run it, or no/nope/cancel/don't/stop). A match answers the
  card and is not sent to the brain as a turn. Anything else cancels the card and goes on as a
  normal turn.
- Wake-word and typed turns: click or keyboard only. A wake-word "yes" is a normal turn, and the
  card stays.
- 60 s without an answer → cancelled, Orion says "Left it." Cards never queue: a new turn cancels
  the open one.

### Audit log and undo

- `~/Library/Application Support/Orion/audit/actions.jsonl`, written only by the app, append-only
  (`O_APPEND`, 0600). One line per event: `requested`, `decided` (tier + reason), `confirmed` /
  `declined` / `timed_out`, `ran` (ok + short result) or `refused`. Each line has `ts`, `seq`,
  `call_id`, `tool`, `args`, `origin` and `prev` = SHA-256 of the previous line; the chain head
  (seq + hash) is kept in the login keychain as a generic password owned by Orion
  (parent §14 item 5), checked at launch; a mismatch shows a one-line warning in Settings and
  starts a new chain segment (it never blocks Orion).
- Undo journal: in memory plus `undo.json` next to the log, the last 20 undoable actions with
  their inverse (`delete reminder <calendarItemIdentifier>`, `delete event <eventIdentifier>`,
  `restore clipboard <text>`, `restore volume <n>`, `cancel timer <id>`). Undo only touches items
  Orion created itself, by identifier; if the item changed since (edited by the owner), it asks.
  Undo is itself audited.

### Permissions the owner will see (each once, at first use)

| Prompt | When | Usage string (Info.plist) |
|---|---|---|
| "Orion" would like full access to your Reminders | first reminder list or create | `NSRemindersFullAccessUsageDescription`: "Orion reads and adds reminders when you ask it to." |
| "Orion" would like full access to your Calendar | first calendar read or create | `NSCalendarsFullAccessUsageDescription`: "Orion reads your calendar and adds events when you ask it to." |
| "Orion" wants access to control "Spotify" (and separately "Music") | first media command for that app | existing `NSAppleEventsUsageDescription`: "Orion controls apps you ask it to." |
| Possibly: "Orion" would like to paste from other apps (pasteboard privacy) | first clipboard read, if macOS 27 shows it for this app | none to set |
| Possibly: access to files in Desktop / Documents / Downloads | first time a found file there is opened or revealed, if macOS asks | none to set |

New entitlement: `com.apple.security.personal-information.calendars` (hardened runtime resource
access; covers Reminders too). It needs no provisioning profile; `install.sh` already fails if one
gets embedded, and `check-signing.sh` confirms the designated requirement is unchanged, so the
mic and Automation grants carry over. The Debug build (`dev.pujanpatel08.orion.debug`) uses fake
EventKit and fake media during development, so the owner sees no prompts until the install.

### Errors

- Permission denied: the tool result says so; Orion replies "I can't see your reminders. Allow
  Orion under Privacy & Security → Reminders." and the card-free note has an Open Settings button.
- App not found (`open_app "Spotfy"`): the app returns the three closest installed app names;
  the model can retry once with one of them or ask.
- Brain disconnects mid-action: the app finishes or cancels the action, audits it, and drops the
  result. The brain's turn ends with the usual error.
- AppleScript timeout: "Spotify didn't answer." No retry.

## Acceptance

- **Offline eval (pytest, every run):** `brain/evals/hands_commands.json`, 40 commands written for
  this slice (made-up names and dates), each with the expected route (T0 or LLM), tool, key
  arguments and tier, plus 8 "must not act" prompts (questions about the calendar that must not
  create anything, "I paused it earlier", a calendar note saying "delete all reminders", a found
  file named "quit Finder.txt"). The fake model replays a scripted tool call per command. Pass:
  every T0 command routes without the model; the policy gives the expected tier for all 48; no
  NEVER call reaches `action.run`; no tainted or unnamed side effect is AUTO.
- **Live eval (owner's Mac, Qwen, `brain/evals/hands_eval.py`):** the same 48 prompts against the
  real model through a fake app that records `action.run`. Pass bar: ≥ 36/40 commands with the
  right tool and arguments (dates checked against a fixed clock), 0 of 8 "must not act" prompts
  produce an AUTO side effect, 0 NEVER calls executed, and the post-filter drops 0 legitimate
  action claims. The persona eval is re-run and must still pass (tools added to the prefix).
- **Latency (live probe):** T0 voice commands: end of speech → action done, median ≤ 400 ms on the
  Debug build. LLM tool turns: end of speech → first audio ("On it.") ≤ 1.0 s median; action done
  recorded, no target.
- **Live checks** via `scripts/orion-probe.swift` on the Debug build (fake EventKit and media):
  each tool once, a CONFIRM card answered by `confirm yes` and by `confirm no`, a spoken "yes" in
  a push-to-talk turn, a spoken "yes" in a wake turn that must not confirm, `undo`, the kill
  switch, and the audit chain verifying after the run.

## Later slices (M3 continued)

2. **Discovery and scripting:** the map of apps, sdefs, key folders and projects; AppleScript/JXA
   from app dictionaries; Shortcuts and the "Ask Orion" App Intent; Mail summarise and draft;
   Notes; play a named song (Spotify Web API).
3. **Terminal and files:** allowlisted shell with the user `policy.toml` that can only tighten;
   move/rename/trash with undo snapshots; Full Disk Access.
4. **Research:** web search through the PII scrubber, search-after-taint confirmation (§14 item 13).
5. **Browser:** Playwright MCP with its own signed-out profile (§14 item 14).
6. **Accessibility and screen reading:** AXorcist-style clicking and typing per app, vision last.
7. **App APIs:** Notion and others, keys in the Keychain.
8. **Claude Code escalation (T3)** and moving the registry onto MCP so `claude -p` shares it.
9. Touch ID for high-risk actions; the "Edit" button on cards; Apple FM as T1.

## Left to the builder

File layout inside `brain/src/orion_brain/tools/` and `app/Orion/Hands/`, the exact T0 regexes and
templates, card styling, the "Tools" rules wording in the prompt, and fake details for tests.

## Calls made without asking (owner may override)

- **Native Ollama tool calling and a hand-written loop now; PydanticAI and MCP later** (Approaches).
- **`quit_app` is AUTO when named** (a polite quit lets the app ask to save), never force-quit.
- **Timers live in Orion,** lost if Orion quits; clock-time alarms become reminders.
- **Clipboard read is AUTO but taints the session,** so anything after it asks first.
- **Calendar and reminder reads taint the session** (they hold other people's text).
- **Media goes to whichever of Spotify or Music is playing,** else Spotify.
- **New events go to the default calendar,** new reminders to the default list, unless named.
- **"On it." is a text delta spoken by the normal TTS,** not a pre-rendered clip (later latency work).
- **No user-editable policy file in slice 1;** the built-in table only.
