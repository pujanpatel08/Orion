# "Hey Orion" wake word and voice latency: design

Date: 2026-12-21. Parent spec: `2026-12-18-orion-design.md` (goal 2, §8.1 wake-word row, §9 M2).
Follows: `2026-12-20-chat-and-voice-design.md` (push-to-talk, built and installed as build 44).

## Why

M2 is "push-to-talk, then always-on 'hey Orion' with the double-check; latency targets measured".
Push-to-talk works. This round adds the hands-free half and measures how fast Orion answers,
so the 1.0 s target in the parent spec stops being a guess.

## Goals

1. Say "Hey Orion, what time is it in Tokyo" from across the desk and get a spoken answer,
   with no key press.
2. Say just "Hey Orion", and the popup opens, listening; the next thing said (within ~6 s)
   is the question. Silence closes the listening state with no note.
3. A "Listen for 'Hey Orion'" switch in Settings → Voice, off by default.
4. Measure end of speech → transcript ready and end of speech → first spoken audio, for both
   push-to-talk and wake turns. Show the last values in the Debug probe and in the system log,
   and record a measured run in a results note in the repo.
5. Measure Orion's CPU while wake listening sits idle. Target: under 3% of one core.

## Non-goals (this round)

- A trained "Orion" wake model (LiveKit WakeWord; still M5).
- Saying "stop" or "Orion, stop" while Orion speaks. Orion is deaf while it speaks (see
  "Not waking itself"), so this isn't trivial; the hotkey already stops speech.
- Speculative LLM start, Smart Turn end-of-turn detection, "On it." clips (later latency work).
- Pausing during calls, ducking music on a wake, and per-setup mic picking beyond skipping
  Bluetooth headsets.
- The owner's own tuning recordings (parent §14 item 10). The targets there (at most one false
  wake a day, 9 of 10 caught) are checked by the owner by ear this round, not measured.

## Anti-goals

- Never record when the switch is off or the mic is denied.
- Speech that isn't a wake is never stored, logged, shown or sent. It lives only in memory long
  enough to be transcribed and checked, then is dropped.
- Never wake on Orion's own voice.
- Never make push-to-talk, typed chat or the hotkey worse.
- Nothing leaves the Mac. No new dependency, binary or network service.

## Constraints

- Only Orion.app touches the mic (CLAUDE.md). The brain only ever gets the text of a wake turn.
- FluidAudio stays pinned at 0.18.7. Parakeet Ultra (already loaded for push-to-talk)
  transcribes. Phonon speaks.
- Signing, bundle ID and `/Applications/Orion.app` don't change, so the mic grant carries over.
- Accept "Ryan" for "Orion" at the start of an utterance (M0: Parakeet heard "Hey/Okay Orion" as
  "Ryan" in 2 of 3 clips; the owner says no Ryan comes up regularly).
- Voice processing (Apple's echo cancellation) ducks other apps' audio, so the parent spec only
  allows it during a conversation, never all day.

## Approaches considered

- **A. FluidAudio's Silero VAD + the Parakeet transcript as the gate (picked).** The mic runs
  continuously; Silero VAD (already inside FluidAudio 0.18.7) cuts speech into segments; each
  finished segment (at most ~10 s) is transcribed by Parakeet, and a text rule decides whether it
  is a wake. No new dependency. Costs: the popup appears only when the whole utterance ends (not
  250 ms after "Orion"), and every bit of speech near the Mac gets transcribed in memory.
- B. sherpa-onnx KWS-Zipformer spotting "Orion", then the Parakeet double-check (the parent
  spec's plan). Faster UI on a wake, but a new ~4 MB native binary and an ONNX runtime, and the
  parent spec already says KWS is too noisy alone: the STT check is what makes it safe.
- C. Apple SpeechAnalyzer transcript gate (OpenClaw's Swabble). A second speech stack beside
  Parakeet, and it runs on Apple's speech service with its own permission.
- D. A trained LiveKit wake model. Best long-term; needs a LiveKit Cloud account to make training
  clips. Stays in M5.

## Design

### How a wake works

1. With the switch on, `WakeListener` opens the mic in *stream* mode: 16 kHz mono chunks, no
   voice processing.
2. Chunks are regrouped to 4096 samples (256 ms, Silero's chunk size) and run through
   `VadManager.processStreamingChunk`. Settings: threshold 0.7, 0.5 s of silence ends speech,
   0.1 s padding. One chunk of pre-roll is kept so the first syllable isn't lost.
3. Speech start → collect samples. Speech end → the segment is finished. A segment that reaches
   10 s is cut there and transcribed. The rest of that utterance is skipped until the VAD reports
   the end.
4. Parakeet transcribes the segment (~35 ms warm). `WakeRule` checks the text:
   - It starts with an optional `hey|ok|okay`, then `orion|ryan` as a whole word (case-insensitive;
     commas, full stops and "!" allowed between; "Orion's" and "Ryanair" don't count).
   - If letters or digits follow, it is a **command**. The whole transcript, cleaned by
     `TranscriptCleanup.clean` ("Hey Ryan, …" → "Hey Orion, …"), is sent as a voice turn (origin
     `.voice`), exactly like push-to-talk.
   - Nothing readable after the name means a **bare wake**. The popup opens in the listening
     state. The next segment that *starts* within 6 s is the question (cleaned, sent as a voice
     turn, no wake phrase needed). No speech in 6 s means back to idle with no note.
   - Anything else is dropped at once. The transcript is a local variable that is never assigned
     to a property, logged, shown or sent. Only a counter goes up (Debug probe).
5. On a wake the popup is shown with the activation chime as the earcon. The listener ignores the
   mic for 400 ms so the chime can't start a segment.

### One mic, two users

`MicCapture` keeps its single `AVAudioEngine` and gains a stream mode next to push-to-talk's
record mode. They never run together:

- `startStream()` returns an `AsyncStream<[Float]>` of 16 kHz chunks with voice processing **off**.
  `start()` (record) keeps voice processing **on**, as today.
- `start()` while streaming, or `startStream()` while recording, throws `MicError.busy`: a guard,
  not a flow.
- The flow is that `VoiceController.begin()` pauses the listener (reason `.pushToTalk`), which
  stops the stream *before* `mic.start()`. `end()` resumes it after `mic.stop()`. The tap is
  removed and reinstalled on each switch, because turning voice processing on or off changes the
  input format.
- A route change (`AVAudioEngineConfigurationChange`, e.g. plugging in a USB mic) restarts the
  stream on the new default input.

### When the listener pauses

It listens only when the switch is on, the mic is granted, Parakeet and the VAD are loaded, and
none of these pause reasons is set:

| Reason | Set by | Mic |
|---|---|---|
| `.pushToTalk` | `VoiceController.begin()` / `end()` | stream stopped |
| `.asleep` | `NSWorkspace.willSleep` / `didWake` | stopped |
| `.screenOff` | `NSWorkspace.screensDidSleep` / `screensDidWake` | stopped |
| `.locked` | `com.apple.screenIsLocked` / `…Unlocked` (distributed) | stopped |
| `.bluetoothInput` | default input is a Bluetooth device (CoreAudio transport type), re-checked on device change | stopped (opening an AirPods mic wrecks playback; parent §8.1) |
| `.micDenied` | permission check when the switch turns on or the app starts | never opened |

Turning the switch off stops the stream at once and the orange dot goes away. Turning it on asks
for the mic the first time (macOS prompt). Denied shows the existing note ("Orion can't hear you.
Allow the microphone in System Settings.") with the Open Settings button, under the switch.
The VAD model (Silero, ~1 MB, from FluidInference's `silero-vad-coreml` on Hugging Face, the
same publisher as the other voice models) downloads to
`~/Library/Application Support/Orion/voice/vad/` the first time the switch is turned on, not
before.

### Not waking itself

Decision: **Orion is deaf while it speaks.** While `Speaker.isSpeaking` is true, and for 500 ms
after, the listener drops every chunk, resets the VAD state and throws away any half-collected
segment. The engine keeps running, so the orange dot doesn't flicker and the first word after
Orion finishes isn't lost to an engine restart.

Why not echo cancellation: it needs voice processing on the input all day, which ducks the
owner's music and video all day (the parent spec rules that out). It also only cancels audio
played through the same engine, and Orion's `AudioPlayer` is a separate engine. The cost is that
you can't interrupt Orion by voice; the hotkey still does it.

`isSpeaking` turns true when a sentence is queued, before any sound plays, so there is no gap
at the start. The Settings voice preview goes through the same `Speaker`, so it's covered too.

### Wake during a reply

A wake can arrive while a reply is still streaming silently (a typed turn) or between turns.
A command or question goes through `ChatController.submit`, which already stops the speaker and
cancels the running reply. A bare wake calls `speaker.stop()` and `chat.muteActiveReply()`, like
push-to-talk's `begin()`. An in-flight wake transcription is dropped if push-to-talk starts
before it finishes (a generation counter).

### Latency

`VoiceLatency` records, per voice turn:

- t0, end of speech: push-to-talk = key or button release; wake = when the VAD reported the end,
  minus its 0.5 s silence wait (so the wait is counted honestly as latency).
- t1, transcript ready: right after Parakeet returns and the text passed the checks.
- t2, first audio: when `AudioPlayer` calls `node.play()` for the first sentence of that reply
  (Phonon's leading silence is already trimmed).

It keeps the last sample (`kind`, `transcriptMs`, `firstAudioMs`), writes one line per turn to the
unified log (subsystem = bundle ID, category `latency`; numbers only, never text), and emits
`OSSignposter` events ("EndOfSpeech", "TranscriptReady", "FirstAudio") for Instruments. The Debug
probe dump shows it as `lastLatency`. Targets (parent §8.1, §14 item 11): 1.0 s to first spoken
word is pass/fail for push-to-talk and a goal for wake turns. Wake turns carry the VAD's 0.5 s
wait, so they will likely miss 1.0 s; the measured numbers go to the owner.

The live check feeds WAVs (made with `say`) through the Debug build's fake mic. The fake mic now
streams too: it plays a WAV into the stream in real time on the probe command `wake feed`, and a
low noise floor otherwise, so the VAD does real work when CPU is measured.

### Brain

No change. Wake turns arrive as ordinary `chat.send` calls with the cleaned text. (M3 will need
the app to tell wake turns from push-to-talk turns, because a spoken "yes" may only confirm in
push-to-talk turns, per parent §14 item 9. Not needed yet: there are no confirmations.)

### Errors

- Mic denied: note under the switch, never records; push-to-talk shows its own note as today.
- VAD or Parakeet not loaded yet: the switch shows "Getting the voice ready…" and listening
  starts when they are loaded.
- `startStream()` fails (no input device): "Orion can't use the microphone right now." under the
  switch; retried on the next resume (wake from sleep, device change, switch toggled).
- A wake whose question is empty or unreadable: back to idle with no note (unlike push-to-talk,
  where the owner pressed a key and expects an answer).

## Left to the builder

File layout inside `Voice/`, test seams (protocols around the VAD and the streaming mic), exact
wording of the switch's caption, and the Debug-only fake mic details.

## Calls made without asking (owner may override)

- **VAD + Parakeet instead of sherpa-onnx KWS.** No new native binary or ONNX runtime. The parent
  spec already said KWS alone is too noisy and the STT check is what makes a wake safe, so the
  check becomes the whole gate. Cost: the popup shows when you stop talking, not 250 ms after
  "Orion".
- **The switch is off by default.** Always-on means an always-open mic and the orange dot.
- **CPU target under 3% of one core** while idle-listening.
- Deaf while speaking, instead of echo cancellation (reasons above). No "stop" by voice.
- Listening pauses when the default input is a Bluetooth headset, the screen is off or locked,
  or the Mac sleeps.
- VAD threshold 0.7 (FluidAudio's default is 0.85, which may miss speech from across the room),
  0.5 s of silence ends a segment, 10 s cap, 6 s window after a bare wake. All are constants, to
  tune on the owner's voice later.
- Wake turns use origin `.voice` like push-to-talk (to split in M3).
- The latency results note goes in `docs/results/2026-12-21-voice-latency.md`.
