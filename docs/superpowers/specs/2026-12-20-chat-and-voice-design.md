# Chat window and push-to-talk voice: design

Date: 2026-12-20. Approved approach: A (native Swift). Parent spec: `2026-12-18-orion-design.md`.

## Why

The owner wants Orion to feel like a chatbot they can talk to. Today it is a Spotlight-style
popup with plain text lines, no history, and no voice. The owner called it "finicky" and the
popup "kind of ugly". This pulls M2 (voice) forward and replaces the M5 "React chat window"
with a native one.

## Goals

1. A chat window: message bubbles, a sidebar of past conversations, a text box and a mic button.
2. The popup restyled to match: bubbles, a mic button, and a button that opens the conversation
   in the window. Popup and window show the same conversation.
3. Push-to-talk: hold the popup hotkey (or press and hold the mic button), speak, release.
   Orion puts your words in the chat as a normal message and answers.
4. Spoken replies in a Phonon voice, chosen by the owner from three samples. Talking or
   pressing the mic again stops Orion mid-sentence.

## Non-goals (this round)

- "Hey Orion" hands-free wake word (next round, after push-to-talk works).
- Tools, actions, confirmation cards (M3).
- Streaming words before the style filter approves a sentence (the owner parked the
  "replies feel slow" fix on 2026-12-20).
- Markdown tables, images, attachments.

## Anti-goals

- Voice must not slow typed chat or break the existing popup hotkey, Esc and click-away behaviour.
- No audio, transcript or conversation ever leaves the Mac; nothing personal goes in the repo.
- Never keep the microphone open when the owner isn't holding the key or button.

## Constraints (from CLAUDE.md and the parent spec)

- Only Orion.app touches the mic. The brain never sees audio, only the transcribed text.
- Stable signing: same bundle ID, same Personal Team identity, installed at /Applications.
- Swift: default MainActor isolation, small files, synchronized folder groups.
- FluidAudio pinned to v0.18.7 (the version M0 measured). Parakeet (final decode, ~35 ms per
  utterance) for speech-to-text; Phonon 31m for speech, with its 130-180 ms of leading silence
  trimmed. Models download once to `~/Library/Application Support/Orion/voice/` and are warmed
  at launch so the first use isn't slow.
- Accept "Ryan" as Parakeet's spelling of "Orion" at the start of an utterance (M0 finding).

## Approaches considered

- **A. Native SwiftUI chat window (picked).** Reuses PopupModel/ChatController and the brain's
  session store; quickest to use daily. Rich cards later cost more Swift work.
- B. React in a WKWebView, as the parent spec planned for M5. Better for rich content, but adds
  a web build and a JS bridge: slower to ship, more moving parts.

## Design

### Brain (Python)

New RPCs on the existing WebSocket:

- `chat.sessions.list {limit}` → `[{id, started_at, last_activity_at, title}]`, newest first.
  Title = the first user message, cut to 60 characters.
- `chat.session.get {id}` → `{id, messages: [{role, content, created_at}]}`.
- `chat.session.new {}` → `{id}`: makes a fresh session the current one.
- `chat.send` gains an optional `session_id`. With it, the reply continues that conversation
  (history comes from it) instead of the 15-minute-idle current session.

The persona prompt, the style filter and their signed-off files do not change.

### App (Swift)

- `ChatStore` (new, observable): the list of conversations, the open conversation's turns,
  and which session is active. The popup and the window both read it, so they always agree.
  PopupModel's turn logic moves into it; its tests move with it.
- `ChatWindow` (new): an NSWindow with a NavigationSplitView. Sidebar: conversations by date
  with a "New chat" button. Detail: bubbles (owner on the right in accent colour, Orion on the
  left in a neutral bubble), a growing text box, a mic button and Stop while replying.
  Opened from the menubar menu ("Open Chat") and from the popup.
- Popup restyle: same panel and hotkey; bubbles instead of plain lines, a mic button in the
  input row, an "open in window" button, and a small listening indicator.
- Voice, in `Voice/` (new):
  - `MicCapture`: AVAudioEngine input with voice processing on only while recording or speaking.
  - `Transcriber`: FluidAudio Parakeet; takes the recorded buffer on release, returns text.
  - `Speaker`: FluidAudio Phonon; speaks each sentence as it arrives (sentences already come
    whole from the brain), trims leading silence, `stop()` within ~200 ms.
  - `VoiceController`: push-to-talk state machine (idle → listening → transcribing → idle),
    stops speech when listening starts, and sends the transcript through ChatStore.
  - Holding the popup hotkey for more than ~300 ms starts listening; a short tap still toggles
    the popup as today.
- Settings: a "Voice" section with the three voice samples (play + choose), and "Speak replies"
  on/off. Replies are spoken only for turns that started by voice, unless that switch says always.
- Info.plist: `NSMicrophoneUsageDescription`. Entitlement: audio input.

### Errors

- Mic denied: the mic button shows a one-line note with a button that opens System Settings.
- Models not downloaded yet: the first press shows "Getting the voice ready…" with progress;
  typing still works.
- Empty transcript: nothing is sent; the popup shows "Didn't catch that."

## Left to the builder

File layout inside the folders above, exact sizes and colours (follow macOS defaults), the
hold-threshold tuning, and test seams for the voice classes (protocols around FluidAudio so
unit tests never load models).

## Calls made without asking (owner may override)

- Menubar item name ("Open Chat").
- Replies spoken only for voice-started turns by default.
- Conversation titles from the first message, no LLM-written titles.
