# Orion stack research (2026-12-18)

Raw findings from four parallel research passes run before the design doc. They were written while the assistant was still called "Jarvis", so read that name as Orion.
Speed and quality figures are mostly vendor or community numbers, and many are from M5 Pro or M2 machines. Milestone M0 re-measures the important ones on the target Mac (M5, 24 GB, macOS 27.3) before anything is committed to.

Design doc: [../superpowers/specs/2026-12-18-orion-design.md](../superpowers/specs/2026-12-18-orion-design.md)

## Voice pipeline

Build the voice pipeline natively in Swift. Put almost all inference on the Apple Neural Engine (ANE) so the local LLM keeps the GPU to itself. The core is FluidAudio (Apache-2.0, v0.17.7, used by VoiceInk, Spokenly, Hex and others), which already ships Silero VAD, streaming Parakeet EOU, batch Parakeet Ultra with custom-vocabulary boosting, the LocalVQE echo canceller, and Kokoro and Phonon TTS on CoreML. For the wake word, train a custom LiveKit WakeWord model (Apache-2.0, released Dec 2026, Swift client, ~7 MB ONNX, about 1.7% of one CPU core). On LiveKit's own benchmark it beats openWakeWord by a wide margin. Add a second check with the already-loaded Parakeet ASR, because the bare 'X' form is the one that false-fires most. Picovoice Porcupine is out: Picovoice said by email that free-tier AccessKeys stop working after June 30, 2026, with no non-commercial tier planned. Apple offers no public custom wake-word or keyword-spotting API in macOS 27. For STT, stream Parakeet EOU 120M for live captions and an end-of-utterance hint. At end of turn, re-decode the utterance with Parakeet Ultra plus your name/slang list (about 50-120 ms on the ANE). Apple SpeechTranscriber is the runner-up: equal accuracy and nothing to download, but its docs list no custom vocabulary. Detect end of turn with Silero VAD v6.3 plus Smart Turn v3.2 (BSD-2, 8 MB). Push-to-talk on the hotkey popup avoids endpointing delay entirely. For the voice, the best free, fast, British-butler option is Gradium Phonon 31m (Apache-2.0, released Oct 2026): 7 en-GB male voices and about 20 ms to first audio on an M5 Pro ANE. Kokoro-82M is the stable runner-up, but its British male voices are only graded C/D. A realistic target is 0.7-1.0 s from end of speech to first spoken word, and under 250 ms from wake word to UI. This needs every model pre-warmed and resident, a short cached LLM prompt prefix, clause-level TTS chunking, and a speculative LLM start. Runner-up stack: a Python Pipecat sidecar. It suits your Python skills but gives you no OS echo cancellation, messier mic permissions, and MLX models that compete with the LLM for the GPU.

### Recommendations

#### Architecture: Swift vs Python
- **Pick:** Native Swift for everything real-time: audio capture/playback (AVAudioEngine), wake word, VAD, turn detection, STT, TTS, AEC and barge-in. Run it in the main app or a Swift LaunchAgent 'voice daemon'. Python only for (a) one-time wake-word training (uv tool) and (b) optionally the LLM/agent 'brain' as a FastAPI/WebSocket sidecar: transcript goes in, a token stream comes out.
- **Runner-up:** Python-first Pipecat sidecar (BSD-2): livekit-wakeword/openWakeWord (Python) -> Silero + LocalSmartTurnAnalyzerV3 -> parakeet-mlx or mlx-audio STT -> Ollama -> Kokoro via mlx-audio. The Swift app is UI only.
- **Why:** CoreML/ANE, VPIO echo cancellation and the TCC mic permission all belong to the signed app bundle. Swift keeps it to one process with no audio IPC hop, and FluidAudio runs on the ANE, leaving the GPU to Ollama/MLX. The user doesn't know Swift, but an AI coding agent can stitch FluidAudio's few-line APIs together.
- **Cost:** Free. All open source (Apache-2.0/MIT/BSD). No accounts needed at runtime.
- **Caveats:** Pre-1.0 libraries: FluidAudio 0.17.x, speech-swift 0.0.30. Pin versions. The Python runner-up has no built-in AEC (needs headphones or WebRTC AEC), and its mic permission lands on whatever launches Python.

#### Always-on custom wake word (stage 1 detector)
- **Pick:** LiveKit WakeWord v2.2.0 (Apache-2.0, repo 2026-12-16). Train 'hey <name>', 'ok <name>' and bare '<name>' as separate ~7 MB ONNX models (or one bare-name model, which also fires on the prefixed forms). Run them via its Swift client. Use the shipped hey_jarvis.onnx as the day-1 placeholder.
- **Runner-up:** openWakeWord (Apache-2.0 code, pretrained models CC BY-NC-SA 4.0; last release v0.6.0 Feb 2024). Train fully offline with Piper TTS via a community pipeline (openwakeword-train / patched 2026 Colab) and run the ONNX graphs through ONNX Runtime in Swift.
- **Why:** Vendor bench (party scenes): 89% recall at 0.5 false alarms/hour vs 46% for openWakeWord 0.6, using 16.5 ms CPU per second of audio vs 29.5. It has a native Swift client and trains on an Apple Silicon Mac (~36 min on an M4 Pro after data generation). Mic frames are 80 ms, at ~1 ms compute per step.
- **Cost:** Runtime free. Training generates ~1,650 clips (+1,150 with --eval) through LiveKit Inference TTS, which needs a LiveKit Cloud project. The Build plan is $0 with $2.50 of inference credits ('~50 minutes'). Unverified whether one phrase fits in that; generate without --eval first.
- **Caveats:** These are LiveKit's own benchmarks, and LiveKit says they may favour its models. Training sends only the wake phrase text to LiveKit, no user audio. Bare single-word names false-fire most, so pick a distinctive 3+ syllable name that is not a common word. openWakeWord's official Colab has bit-rotted (2022-era deps).

#### Wake word verification + zero-training fallback (stage 2)
- **Pick:** Keep a 2 s ring buffer. On a stage-1 hit, show the UI immediately in a 'tentative' state while the already-loaded Parakeet model transcribes the buffer and fuzzy/phonetically matches the name. Dismiss silently if there is no match. For instant renames without retraining, use open-vocabulary KWS-Zipformer-3M (sherpa-onnx v2.0.4, Swift example keyword-spotting-from-file.swift; or speech-swift's SpeechWakeWord CoreML port, ~4 MB, RTF 0.04).
- **Runner-up:** openWakeWord custom verifier model (speaker-specific second stage trained on ~dozens of your own clips).
- **Why:** Open-vocab KWS needs no training, and you tune it per keyword with boost ':1.5' and threshold '#0.35'. But the published speech-swift test shows 88% recall and 0.27 false positives per negative utterance, too noisy to run alone always-on. ASR verification makes 'X' in normal conversation much safer.
- **Cost:** Free (Apache-2.0).
- **Caveats:** The KWS-Zipformer English checkpoint is GigaSpeech-only; other languages need an icefall fine-tune. The ASR check adds ~50-100 ms, so do it asynchronously and never block the UI on it.

#### Streaming STT (live captions + end-of-utterance hint)
- **Pick:** FluidAudio Parakeet EOU 120M (NVIDIA Open Model License), 320 ms chunks. LibriSpeech-clean WER 4.88%, 19x real-time on an M2. Emits partials plus an end-of-utterance token.
- **Runner-up:** Apple SpeechTranscriber (macOS 26+, on-device, OS-managed assets). LibriSpeech clean/other WER 2.12%/4.56% on an M2 Pro (Inscribe, Jul 2026), and ~125-132 ms median post-speech latency in one vendor test.
- **Why:** Lowest-latency streaming partials on the ANE with a small footprint. For better streaming accuracy plus punctuation, Nemotron Speech Streaming EN 0.6B at the 560 ms tier gets 2.28-2.71% WER at ~40x RTFx on an M5 Pro.
- **Cost:** Free. NVIDIA Open Model License for EOU/Nemotron. FluidAudio is Apache-2.0.
- **Caveats:** EOU at 160 ms chunks degrades to 8.23% WER. Apple's docs document contextualStrings/custom vocabulary for DictationTranscriber, not SpeechTranscriber, and SpeechTranscriber covers far fewer locales. Parakeet EOU is English-only.

#### Final transcript + names/slang (custom vocabulary)
- **Pick:** At endpoint, re-decode the whole utterance with FluidAudio Parakeet Ultra (CC-BY-4.0; int8 encoder 595 MB on the ANE). LibriSpeech clean/other 2.13/3.81% vs v3's 2.27/4.12%. Use CTC vocabulary boosting (Parakeet CTC 110M/0.6B, ~130 MB, 'without retraining') fed from the memory system's lexicon of names, slang and app names.
- **Runner-up:** Parakeet Unified EN 0.6B batch: 2.15% WER, 123x RTFx on an M5 Pro, with native punctuation and capitalization. Or WhisperKit / Argmax OSS SDK v1.2.0 (MIT, released 2026-12-18) with Whisper large-v3-turbo and prompt-based biasing.
- **Why:** Batch re-decode of a ~5 s utterance at ~100x real-time takes ~50 ms and is more accurate than streaming. Vocabulary boosting fixes proper nouns, and the vocab list can grow automatically as the assistant learns the user.
- **Cost:** Free.
- **Caveats:** The CTC boosting models are English-only (v3-family models have a separate multilingual bias API). WhisperKit's custom vocabulary and best real-time streaming are in the paid Argmax Pro SDK. Expect ~15 s for the first CoreML compile, so pre-warm.

#### VAD
- **Pick:** Silero VAD v6.3 (MIT, released 2026-11-23) via FluidAudio VadManager (CoreML).
- **Runner-up:** Apple SpeechDetector (macOS 26+). It only works paired with a Speech transcriber module, so it is useless for gating a third-party pipeline.
- **Why:** Sub-millisecond per 32 ms chunk, the de facto standard, already inside FluidAudio. Use it to gate turn detection and barge-in, not the wake word (which is cheap anyway).
- **Cost:** Free.
- **Caveats:** Plain silence timeouts are either slow or cut people off mid-sentence. Pair with Smart Turn.

#### End-of-turn detection
- **Pick:** Silero VAD at ~250-300 ms of silence, then Smart Turn v3.2 (BSD-2, ~8 M params, 8 MB int8, 23 languages; CoreML port aufklarer/Smart-Turn-v3.2-CoreML via speech-swift). If it says incomplete, wait up to ~1.2 s more. Also listen to Parakeet EOU's token. The hotkey popup uses push-to-talk (release = end of turn).
- **Runner-up:** Parakeet EOU's own end-of-utterance token + Silero timeout only.
- **Why:** Smart Turn runs in a few ms after a VAD pause and stops mid-sentence pauses from ending the turn. Push-to-talk removes endpointing latency entirely.
- **Cost:** Free.
- **Caveats:** Soniqo's Oct 2026 on-device benchmark (M5 Pro) measured median turn-end delays of ~1.0-1.6 s for Smart Turn / Silero-timeout configurations at its own settings. Tune aggressively and measure on your own speech.

#### Echo cancellation + barge-in
- **Pick:** AVAudioEngine voice processing: inputNode.setVoiceProcessingEnabled(true), with TTS played through the same engine. Set voiceProcessingOtherAudioDuckingConfiguration (macOS 14+) to minimal ducking. Enable VP only in the 'conversation' state, not during idle wake-word listening. Barge-in: VAD on the AEC-cleaned mic during playback, ≥0.4 s of speech (speech-swift's minInterruptionDuration default) -> stop audio within ~50 ms, cancel the LLM stream, and truncate the assistant turn to what was actually spoken.
- **Runner-up:** LocalVQE neural AEC + noise suppression (Apache-2.0; FluidAudio beta / speech-swift v1.4-AEC). 16 ms algorithmic latency, uses your own TTS samples as the far-end reference. Near-end word recall 44.1%->77.6%, far-end leakage 34.0%->1.1%. No system-wide ducking.
- **Why:** VPIO is built in, free and robust on laptop speakers. LocalVQE avoids VPIO's ducking and mic-gain side effects.
- **Cost:** Free.
- **Caveats:** VP can't be toggled while the engine is running (~100-300 ms glitch to switch). The AEC needs ~200 ms to converge, so ramp playback volume up. VP ducks other apps' audio by default. With headphones, AEC is barely needed.

#### TTS (primary assistant voice)
- **Pick:** Gradium Phonon 31m EN (Apache-2.0 weights and voices, released 2026-10-19) via FluidAudio PocketTtsSmallManager(model: .phonon31m). en-GB male voices: Alfie, Hugh, Edwin, Spencer, Toby, Teddy, Reuben, plus characters such as 'Sir Bramwell'. ~20 ms to first audio, 19-25x real-time on an M5 Pro ANE, streaming 80 ms frames, ~171 MB download, macOS 15+. Built-in English text normalizer for numbers, emails and URLs.
- **Runner-up:** Kokoro-82M (Apache-2.0) via FluidAudio KokoroAneManager v3. On an M5 Pro / macOS 27.0 / 24 GB: 241/305 ms p50/p95 per English sentence, 31x RTFx, 881 MB RSS, 0.68% WER. Not streaming, so chunk by clause.
- **Why:** The only measured option that is free, permissively licensed, truly streaming, has ~20 ms first audio, and ships several British male voices. That suits a Jarvis/butler persona without cloning anyone.
- **Cost:** Free.
- **Caveats:** Phonon is two months old and English-only, and its expressiveness is limited at 31M params. No [laugh]-style tags. Only the 31m model is Apache; Phonon 40m/13.3m/6.8m/4.5m are CC BY-NC 4.0. Kokoro's British males are graded C (bm_george, bm_fable) and D/D+ (bm_daniel, bm_lewis); its best voice af_heart is American female. First ANE compile for PocketTTS-small hosts is 10-150 s, so pre-warm at login.

#### TTS (optional expressive tier / custom voice)
- **Pick:** Argmax TTSKit (MIT SDK) running Qwen3-TTS 1.7B on CoreML: style instructions ('dry, warm, amused'), real-time streaming playback, ~2.2 GB, macOS-only. Use it for longer or emotional replies when latency matters less. For a unique custom butler voice: voice-design a synthetic reference clip (Qwen3-TTS VoiceDesign or VoxCPM2) or record a consenting friend, then clone it into Kyutai Pocket TTS 100M (CC-BY-4.0, gated) via FluidAudio cloneVoice().
- **Runner-up:** Chatterbox-Turbo 350M / Nano 110M (MIT, native [laugh]/[chuckle]/[cough] tags; Nano is in FluidAudio beta). Repo archived, no further updates.
- **Why:** Adds expressiveness beyond Phonon/Kokoro without paid APIs.
- **Cost:** Free.
- **Caveats:** No published TTSKit latency on Apple Silicon: measure before using it on the hot path. Rejected for real-time on this Mac: Orpheus 3B (measured ~1.75x slower than real time on a Mac M4), StyleTTS2 (~1.6 s first audio), Dia/Dia2 (Dia2 real streaming still 'upcoming', CUDA-first), Sesame CSM-1B (runs via MLX, but no Mac latency figure found; unverified). Never clone a real actor.

#### Fallback / zero-setup voices
- **Pick:** AVSpeechSynthesizer with downloaded Enhanced/Premium voices (offline, free) as an emergency fallback if models fail to load.
- **Runner-up:** Piper (now OHF-Voice/piper1-gpl, GPL-3.0); fine for personal use.
- **Why:** Always available and needs no model download.
- **Cost:** Free.
- **Caveats:** Noticeably more robotic than neural TTS. Personal Voice is the user's own recorded voice, which needs permission and is not a Jarvis voice. Not verified whether macOS 27 exposes Siri-grade voices to third-party apps.

#### Audio device + always-on policy
- **Pick:** Pin wake-word capture to the built-in MacBook mic, never AirPods. Auto-pause listening when another app is in a call or the screen is locked, and optionally on battery below ~20%. Menubar toggle plus a hotkey mute. Accept the orange mic indicator.
- **Runner-up:** Hotkey-only mode (no always-on) when on battery.
- **Why:** Opening the AirPods mic forces Bluetooth HFP/SCO and drops music playback quality until the mic is released. Always-on detection costs ~1-3% of one core.
- **Cost:** Free.
- **Caveats:** There is no supported way to hide the orange dot per app. The only off switch (RecordingIndicatorUtility) needs SIP disabled, so don't. No published battery figure for always-on listening on an M5: measure with powermetrics or Activity Monitor's Energy Impact.

#### End-to-end latency budget (targets on this M5)
- **Pick:** Wake -> UI: detector 80-160 ms after the name ends + UI ~30 ms + async ASR verify 50-100 ms; target ≤250 ms, with an earcon at detection. End of speech -> first audio: endpoint 250-400 ms (0 with push-to-talk) + Parakeet Ultra final 50-120 ms + LLM time to first token 150-400 ms (4-8B Q4 model, cached static prefix; estimate) + first clause of 6-12 tokens 100-250 ms + Phonon first audio 20-40 ms (Kokoro 150-300) + output buffer 20-40 ms ≈ 0.6-1.3 s; target ≤1.0 s.
- **Runner-up:** Same pipeline with Kokoro and a silence timeout only: ~1.2-1.8 s.
- **Why:** The levers: keep every model resident and pre-warmed (Ollama keep_alive=-1). Keep the system/persona prompt prefix static so its KV cache is reused, and inject memory facts late and briefly. Start the LLM speculatively when Smart Turn says 'complete' and cancel if the user resumes. Chunk TTS at the first clause or comma after ~5 words. Play a cached 'Right away.' for tool calls. Keep a pre-roll buffer so 'Jarvis, what's…' spoken in one breath isn't clipped. Keep a follow-up window of ~8 s without a wake word.
- **Cost:** Free.
- **Caveats:** The ASR/TTS figures come from FluidAudio's M5 Pro / M2 measurements. The base M5 has a same-generation ANE but fewer GPU cores, so re-measure. The LLM numbers are estimates outside this area: a 2k-token dynamic prompt at ~1-2k tok/s prefill alone costs 1-2 s.

### Options considered

| Component | Option | Verdict |
|---|---|---|
| Wake word | LiveKit WakeWord v2.2 (custom-trained ONNX, Swift client) | PICK. Best measured accuracy/CPU, Apache-2.0. One-time training needs LiveKit Cloud free credits. |
| Wake word | openWakeWord (+ pretrained hey_jarvis) | RUNNER-UP / fully offline path. Proven, but the repo is stale, training is painful, and models are NC-licensed. |
| Wake word | sherpa-onnx / speech-swift KWS-Zipformer-3M open-vocab | Use as the no-training fallback and for instant renames. Too many false alarms to run alone. |
| Wake word | Picovoice Porcupine | REJECT. Free tier ended 2026-06-30 per Picovoice email, and it needs an online AccessKey. |
| Wake word | Apple SpeechAnalyzer/SpeechDetector/SoundAnalysis | REJECT for wake word. No KWS API in macOS 27; SpeechDetector is VAD tied to a transcriber. |
| Wake word | microWakeWord / nanowakeword | Skip. Built for microcontrollers, and recall at 0.5 false alarms/hour was much lower in LiveKit's bench. |
| STT | FluidAudio Parakeet EOU 120M (stream) + Parakeet Ultra (final) + CTC boosting | PICK. ANE, low latency, custom vocabulary, Apache SDK. |
| STT | FluidAudio Nemotron Speech Streaming EN 0.6B (560 ms tier) | Strong alternative: single model with punctuation and 2.3-2.7% WER. Higher chunk latency. |
| STT | Apple SpeechTranscriber (macOS 26/27) | RUNNER-UP. Accurate, free, no downloads; no custom vocabulary; fewer locales. |
| STT | WhisperKit / Argmax OSS v1.2.0 | OK but slower than Parakeet. Custom vocabulary and best streaming are in the paid Pro SDK. |
| STT | whisper.cpp | Fine for a Python sidecar or batch work; not the best streaming choice. Current version not verified. |
| STT | MLX (parakeet-mlx, mlx-audio Whisper/Parakeet/Voxtral, Kyutai STT via speech-swift) | Works, but runs on the GPU and competes with the LLM. Use only in the Python runner-up stack. |
| VAD/turn | Silero VAD v6.3 + Smart Turn v3.2 | PICK. |
| VAD/turn | Parakeet EOU token only / silence timeout | Fallback. Simpler, but slower or more error-prone turn ends. |
| AEC | AVAudioEngine voice processing (VPIO) | PICK while in conversation. |
| AEC | LocalVQE neural AEC (FluidAudio/speech-swift) | RUNNER-UP (beta). No ducking; uses TTS samples as the reference. |
| TTS | Gradium Phonon 31m via FluidAudio | PICK. Apache-2.0, ~20 ms first audio, British male voices. Very new. |
| TTS | Kokoro-82M (FluidAudio KokoroAne v3 / mlx-audio / kokoro-ios) | RUNNER-UP. Stable and fast; British male voices are weak (C/D grade). |
| TTS | Qwen3-TTS 0.6B/1.7B via Argmax TTSKit or mlx-audio | Optional expressive tier. Heavier, latency unmeasured. |
| TTS | Chatterbox Turbo/Nano | Optional (paralinguistic tags). Archived repo, beta CoreML port. |
| TTS | Kyutai Pocket TTS 100M | Use for a voice cloned from a consenting or voice-designed reference. CC-BY-4.0, 26 ms first audio, 6.5x RTFx. |
| TTS | Supertonic-3 | Fast (81 ms, 94x RTFx), but OpenRAIL-M and no British male voice was found to check. |
| TTS | Orpheus 3B / Sesame CSM-1B / Dia / Dia2 / StyleTTS2 | REJECT for real-time on this Mac: too slow (Orpheus ~1.75x slower than real time on M4; StyleTTS2 ~1.6 s first audio), streaming incomplete (Dia2), or unmeasured and heavy (CSM). |
| TTS | AVSpeechSynthesizer premium voices / Personal Voice; Piper | Fallback only. More robotic; Personal Voice is the user's own voice; Piper is GPL-3.0. |
| Pipeline framework | Native Swift (FluidAudio + LiveKit WakeWord Swift + Smart Turn CoreML) | PICK. |
| Pipeline framework | Python Pipecat sidecar | RUNNER-UP. Fastest for a Python developer to prototype; weaker AEC, permission and GPU-contention story. |
| Pipeline framework | Full-duplex speech-to-speech (VoiceChat 11B, PersonaPlex 7B via speech-swift) | Not now. ~8.7 GB RSS and it would replace your own LLM/tool brain. Watch for 2027. |

### Gotchas

- Picovoice Porcupine is no longer free. Picovoice emailed that free-tier AccessKeys would be disabled June 30, 2026, with 'no non-commercial tier planned' (reported on the Home Assistant forum, 2026-06-04). The SDK validates the key online at startup. I found no official Picovoice announcement page, and the pricing page returned empty when fetched.
- Apple has no public custom wake-word or keyword-spotting API. The Speech 'June 2026' update only added AssetInputSequenceProvider, CaptureInputSequenceProvider and AnalyzerInputConverter. SpeechDetector is VAD that works only alongside a transcriber. 'Hey Siri' low-power hardware is not exposed. Running SpeechTranscriber continuously as a wake word is possible but wasteful and undocumented for power. I could not find a SoundAnalysis keyword-spotting path; it is not designed for words (inference, not verified).
- SpeechTranscriber custom vocabulary: Apple documents contextualStrings (≤100 phrases) and SFSpeechLanguageModel for DictationTranscriber, the older dictation model, not for SpeechTranscriber.
- openWakeWord pretrained models (including hey_jarvis) are CC BY-NC-SA 4.0, which is fine for personal use. The repo is effectively unmaintained (v0.6.0, Feb 2024), and the official Colab training notebook is broken on modern Python.
- LiveKit WakeWord training is not fully offline. It generates training speech through LiveKit Cloud Inference TTS. The free Build plan has $2.50 of credits (~50 min). Whether one phrase with --eval (~2,800 clips) fits is unverified.
- Open-vocabulary KWS (KWS-Zipformer-3M) false-fires a lot on its own: 0.27 false positives per negative utterance on speech-swift's small LibriSpeech test. Use it only with ASR verification.
- A bare '<name>' trigger fires whenever the user mentions the assistant in conversation or a video says it. Use ASR verification, a short-pause requirement, and a distinctive 3+ syllable name. 'Jarvis' is short, and also the name of a TV/film AI that comes up in videos.
- The orange mic indicator stays on whenever you listen, and it can't be hidden per app. RecordingIndicatorUtility requires disabling SIP; don't.
- AirPods: opening their mic switches to Bluetooth HFP/SCO and degrades all playback. Always select the built-in mic explicitly; macOS sometimes reverts the input to the AirPods.
- AVAudioEngine voice processing ducks other apps' audio, lowers mic gain, can't be toggled while the engine runs, and needs ~200 ms to converge (Apple forum guidance). Play TTS through the same engine or the AEC has no reference signal.
- Expect first-load CoreML/ANE compiles of ~15 s for ASR and 10-150 s for PocketTTS-small/Phonon. Pre-warm at login and show a 'warming up' state. Never load models lazily on the first wake word.
- GPU contention: MLX-based audio models (mlx-audio, parakeet-mlx, Kokoro-MLX) compete with Ollama on the GPU and slow LLM time to first token. Keep STT/TTS on the ANE via FluidAudio. Kokoro ANE v3 still uses the CPU/GPU for its generator stage.
- Memory: the voice stack is ~1.5-2.5 GB resident (Parakeet Ultra 595 MB encoder, EOU, CTC boost ~130 MB, Kokoro ~0.9 GB RSS or Phonon, Silero, Smart Turn 8 MB, wake models ~7 MB each). That leaves roughly 16-18 GB for the LLM plus macOS on 24 GB; avoid LLMs over ~12 GB.
- License traps: Phonon 31m is Apache-2.0, but Phonon 40m/13.3m/6.8m/4.5m are CC BY-NC 4.0. Pocket TTS 100M is CC-BY-4.0 and gated on HF. Parakeet EOU and Nemotron are under the NVIDIA Open Model License. Piper moved to GPL-3.0. The Chatterbox repo is archived (MIT, no updates). Gradium's terms forbid impersonation or cloning without consent.
- Benchmarks are mostly vendor- or library-run, mostly on M5 Pro or M2, not the base M5. LiveKit, Argmax and IraVoice benchmark their own products. Re-measure on this machine before committing.
- Published on-device turn-detection delays (Soniqo, Oct 2026) are 1.0-1.6 s median at default settings. Sub-second replies need aggressive tuning, a speculative LLM start, or push-to-talk.
- Privacy: wake-word training sends only the phrase text to LiveKit. All runtime audio stays on-device. Never put user details in web searches or model-download requests.

### Sources

- [FluidAudio README (v0.17.7, models, licenses, showcase apps)](https://github.com/FluidInference/FluidAudio)
- [FluidAudio Models.md (Parakeet Ultra/EOU/Unified, Nemotron, LocalVQE, TTS catalog)](https://raw.githubusercontent.com/FluidInference/FluidAudio/main/Documentation/Models.md)
- [FluidAudio ASR Benchmarks (Parakeet EOU 320/160 ms WER, Nemotron tiers, Unified)](https://raw.githubusercontent.com/FluidInference/FluidAudio/main/Documentation/Benchmarks.md)
- [FluidAudio TTS Benchmarks (Kokoro ANE v3 on M5 Pro / macOS 27.0, PocketTTS TTFT, Supertonic-3)](https://raw.githubusercontent.com/FluidInference/FluidAudio/main/Documentation/TTS/Benchmarks.md)
- [FluidAudio CTC custom vocabulary boosting](https://raw.githubusercontent.com/FluidInference/FluidAudio/main/Documentation/ASR/CustomVocabulary.md)
- [FluidAudio PocketTTS / Phonon 31m doc (~20 ms first audio on M5 Pro, voices, cloning)](https://raw.githubusercontent.com/FluidInference/FluidAudio/main/Documentation/TTS/PocketTTS.md)
- [Gradium Phonon 31m EN model card (Apache-2.0)](https://huggingface.co/gradium/phonon-31m-en)
- [Gradium Phonon voice catalog (en-GB male voices)](https://huggingface.co/gradium/phonon-voices)
- [Kyutai Pocket TTS (CC-BY-4.0)](https://huggingface.co/kyutai/pocket-tts)
- [Kokoro-82M VOICES.md (British voice grades)](https://huggingface.co/hexgrad/Kokoro-82M/blob/main/VOICES.md)
- [LiveKit WakeWord repo (v2.2.0, benchmarks, Swift client)](https://github.com/livekit/livekit-wakeword)
- [LiveKit WakeWord TRAINING.md (clip counts, Mac training time, LiveKit Inference TTS)](https://github.com/livekit/livekit-wakeword/blob/main/client/python/TRAINING.md)
- [LiveKit pricing (Build plan $0, $2.50 inference credits)](https://livekit.com/pricing)
- [openWakeWord README (license, hey_jarvis, FAR/FRR targets)](https://github.com/dscripka/openWakeWord)
- [Home Assistant forum: Picovoice confirmed free-tier AccessKeys stop after June 30, 2026](https://community.home-assistant.io/t/fyi-picovoice-confirmed-free-tier-accesskeys-will-stop-working-after-june-30-2026/1012744)
- [Picovoice Porcupine repo](https://github.com/Picovoice/porcupine)
- [sherpa-onnx keyword spotting docs](https://k2-fsa.github.io/sherpa/onnx/kws/index.html)
- [sherpa-onnx repo (v2.0.4, Swift examples)](https://github.com/k2-fsa/sherpa-onnx)
- [speech-swift (Apache-2.0; KWS, Smart Turn CoreML, VoicePipeline, LocalVQE)](https://github.com/soniqo/speech-swift)
- [Soniqo wake-word guide (KWS-Zipformer-3M recall/FP)](https://soniqo.audio/guides/wake-word)
- [Soniqo voice agents pipeline (minInterruptionDuration, components)](https://soniqo.audio/voice-agents)
- [Soniqo voice-agent benchmarks, Oct 2026 (turn-end delays on M5 Pro)](https://soniqo.audio/blog/voice-agent-benchmarks)
- [Pipecat Smart Turn v3.2 (BSD-2)](https://github.com/pipecat-ai/smart-turn)
- [Silero VAD (MIT, v6.3)](https://github.com/snakers4/silero-vad)
- [Apple SpeechTranscriber docs](https://developer.apple.com/documentation/speech/speechtranscriber)
- [Apple AnalysisContext.contextualStrings docs (DictationTranscriber)](https://developer.apple.com/documentation/speech/analysiscontext/contextualstrings)
- [Apple SpeechDetector docs](https://developer.apple.com/documentation/speech/speechdetector)
- [Apple Speech framework updates (June 2026)](https://developer.apple.com/documentation/updates/speech)
- [Gigazine on Inscribe SpeechAnalyzer benchmark (Jul 2026)](https://www.gigazine.net/gsc_news/en/20260714-apple-speech-analyzer-benchmark/)
- [IraVoice: SpeechAnalyzer vs whisper.cpp 40-speaker benchmark](https://dev.to/iravoice/apple-speechanalyzer-vs-whispercpp-a-40-speaker-mac-benchmark-40i4)
- [Argmax OSS Swift (WhisperKit/TTSKit, MIT, v1.2.0)](https://github.com/argmaxinc/argmax-oss-swift)
- [Resemble AI Chatterbox (MIT, archived; Turbo/Nano tags)](https://github.com/resemble-ai/chatterbox)
- [Nari Labs Dia2](https://github.com/nari-labs/dia2)
- [Local TTS comparison incl. Orpheus 3B on Mac M4](https://tts-comparison-4hg.pages.dev/)
- [Piper (OHF-Voice/piper1-gpl, GPL-3.0)](https://github.com/OHF-Voice/piper1-gpl)
- [WWDC23 'What's new in voice processing' (ducking config)](https://developer.apple.com/videos/play/wwdc2023/10235/)
- [Apple forum: AEC convergence / ramp playback](https://developer.apple.com/forums/thread/829784)
- [Ollama MLX backend preview (M5 prefill/decode)](https://ollama.com/blog/mlx)
- [RecordingIndicatorUtility (requires SIP off)](https://github.com/cormiertyshawn895/RecordingIndicatorUtility)
- [AirPods stuck in 16 kHz HFP mode on Mac (background)](https://www.jeffgeerling.com/blog/2018/airpods-get-stuck-low-quality-16-khz-audio-mode-when-starting-vm/)

## Brain (LLM + tool calling)

Use a tiered brain, with almost everything running locally. Apple's on-device Foundation Model (AFM 3 Core, about 3B) is the router and handles quick Mac commands. I tested it on this Mac: available, 8,192-token context, 61-65 tok/s, 0.73 s to first token when warm, and a full tool-call turn in about 0.8 s. It is free and the system manages its memory. It is not good enough to be the main conversational brain: the context is small, it has no reasoning mode, it has guardrails, and you cannot pin a model version. Apple's larger Private Cloud Compute model is effectively closed to a personal tool. It requires the App Store Small Business Program plus an entitlement, and the fm CLI's terms forbid programmatic use. The default local brain should be Qwen3.5-9B with thinking off (Ollama tag qwen3.5:9b-nvfp4, 7.2 GB, Apache 2.0). It is the strongest tool-caller that leaves room in 24 GB for speech-to-text, text-to-speech and other apps. Self-reported scores are BFCL-V4 66.1 and TAU2 79.1. On HomeSec-Bench it scored 92.7% against 69.8% for gpt-oss-20b. Community runs on this exact chip (M5, 10-core GPU, 24 GB) measured about 25-27 tok/s. gpt-oss-20b is the runner-up: MLX build, about 11.7 GB peak, 42.3 tok/s measured on this same M5 configuration, 1.1 s to first token on a 1K-token prompt. Most 2026 models at the 26-35B level are 16-37 GB and do not fit comfortably: Gemma 4 26B, Qwen3.8-27B, Qwen4-35B-A3B, Inkling-2-mini, Nemotron 3.5. For hard multi-step work and coding, delegate to Claude Code headless (claude -p with stream-json, or claude-agent-sdk) signed in with your own subscription. Anthropic's help center (updated Oct 30, 2026) says this is allowed for your own use and draws from your normal plan limits, which are shared with claude.ai. Do not use --bare, which needs an API key, and never offer this login to anyone else. Free cloud tiers are now thin and churning. Groq is about 100 requests/day; Gemini Flash's free tier is about 20 requests/day and trains on your data. GitHub Models has been retired, and Cerebras is now a 30-day trial. Treat them as optional boosts for non-personal requests only. For the agent loop, use PydanticAI in a Python sidecar. Expose tools over MCP (stable spec 2026-07-28), so the same tools serve the local agent and delegated Claude Code runs. Mac tools that need macOS permissions (TCC) should live in the signed Swift app, using the Swift MCP SDK 1.0.0.

### Recommendations

#### Router, quick Mac commands, background memory extraction
- **Pick:** Apple Foundation Models on-device (SystemLanguageModel, AFM 3 Core about 3B), via Swift FoundationModels or apple_fm_sdk 0.2.3 for Python (Apache-2.0, released 2026-12-08). Use @Generable output for intent and slots: {chitchat, mac_command, web_question, multi_step, coding, remember_fact}. Its Tool protocol handles fast-path commands.
- **Runner-up:** qwen3.5:0.8b-nvfp4 (1.0 GB) or qwen3.5:2b-nvfp4 (2.5 GB) on Ollama. Or skip the LLM entirely: a nearest-neighbor classifier over canonical intents using EmbeddingGemma-2, under 50 ms.
- **Why:** Measured on this Mac (macOS 27.3, M5, 24 GB): available, contextSize 8192, 61-65 tok/s decode. Time to first token is 0.73 s warm and 1.75 s cold. A complete tool-calling turn ('turn it down to like thirty percent' to set_volume(30)) took 0.76-0.84 s. Guided generation keeps tool arguments schema-valid. It costs no extra app RAM, works offline, and is private.
- **Cost:** Free. No download, no account, no API key. Requires Apple Intelligence to be on (it is on this Mac).
- **Caveats:** Not suitable as the main brain. 8K context cannot hold persona, memories, tool schemas and history together. No on-device reasoning mode. Guardrails can refuse requests. There is no API to pin a model version, so behavior can change with OS updates; keep an eval set. Developers reportedly get the 3B Core model, not the 20B 'Core Advanced' model (secondary source, unverified). Apple's materials do not mention adapters for AFM 3.

#### Default local conversational and agent model (chit-chat, Q&A, normal tool tasks)
- **Pick:** Qwen3.5-9B with thinking off. Ollama tag qwen3.5:9b-nvfp4 (7.2 GB, MLX engine), or qwen3.5:9b-q4_K_M (6.6 GB, llama.cpp). Apache-2.0, 256K context, accepts images.
- **Runner-up:** gpt-oss-20b (Apache-2.0, 128K context, adjustable reasoning effort). Run the MLX MXFP4 build in LM Studio or mlx-lm: about 11.7-12.1 GB, 42.3 tok/s decode, 895 tok/s prefill, 1.1 s to first token on a 1K prompt, all measured on M5 10-core 24 GB. The Ollama gpt-oss:20b tag is a 14 GB GGUF with no MLX tag. Stretch option if you raise iogpu.wired_limit_mb and close apps: Gemma 4 26B-A4B (qat or nvfp4, 16 GB, tau2 68.2%).
- **Why:** Best tool-use evidence among models under 10 GB. Self-reported BFCL-V4 66.1 and TAU2 79.1. Independent HomeSec-Bench: 92.7% against 69.8% for gpt-oss-20b. Decode is about 25-27 tok/s on M5 10-core 24 GB (oMLX community runs), far faster than speech playback. Image input enables 'what's on my screen'. At about 8 GB including KV cache, it leaves room for speech-to-text, text-to-speech, embeddings and your apps. A 20B-class model with the voice stack would push 24 GB into memory pressure.
- **Cost:** Free (Apache-2.0). One-time download of about 7 GB.
- **Caveats:** Thinking is on by default. Disable it with think:false or enable_thinking false; the /no_think switch does not work on Qwen3.5. Less world knowledge than gpt-oss-20b. It is a Feb 2026 model, and Qwen4 has no small sizes yet. Expected first-spoken-sentence time with a warm prompt cache is about 1 s; that is my estimate, not a measurement. A/B test it against gpt-oss-20b on 30 of your real commands before committing. Newer 9B agent models (mimo-v2.6 9b, ornith-1.5 9b) are unverified.

#### Local inference runtime
- **Pick:** Ollama 0.40.x (already installed; MIT; v0.40.24 released 2026-12-17). Its MLX engine runs -mlx and nvfp4 tags; GGUF tags go through llama.cpp. It offers OpenAI-compatible /v1 plus native tool calling, keep_alive, and model management.
- **Runner-up:** LM Studio 0.4.29 (already installed; MLX engine; free but closed-source), or mlx-lm 0.32.2 server for maximum speed (fewer tool-parsing features).
- **Why:** MLX is clearly faster than llama.cpp on Apple Silicon. In one independent test of Qwen3.5-35B-A3B: mlx-lm 131.8 tok/s, raw llama.cpp 72.4, Ollama's llama.cpp path 48.1. Ollama's MLX engine went from 58 to 112 tok/s, but that compares NVFP4 against Q4_K_M, so it is not like-for-like. Ollama says NVFP4 is about 20% faster than q4_K_M (June 2026). On M5, MLX uses the GPU neural accelerators: Apple measured 3.3-4x faster time to first token than M4.
- **Cost:** Free (MIT).
- **Caveats:** Set OLLAMA_CONTEXT_LENGTH to 32768 or more. On machines under 24 GiB of GPU memory Ollama defaults to a 4K context, which silently truncates tool schemas. The MLX preview blog (Mar 2026) asked for more than 32 GB of unified memory, so check that nvfp4 tags load on 24 GB; if not, fall back to q4_K_M or LM Studio MLX. Set keep_alive=-1 for the main model.

#### Hard multi-step tasks and coding (escalation)
- **Pick:** Claude Code headless with your subscription login. Run claude -p --output-format stream-json --verbose --include-partial-messages. Either keep one long-lived process with --input-format stream-json, or use the Python claude-agent-sdk 0.2.199 (MIT), which wraps the same binary. Add --strict-mcp-config --mcp-config jarvis-tools.json --permission-mode auto --permission-prompts none for unattended runs, plus --append-system-prompt, --json-schema, --resume. All flags verified on installed Claude Code 2.1.348.
- **Runner-up:** Groq free tier gpt-oss-120b (about 500 tok/s) or qwen/qwen3.8-27b (preview), for non-personal one-shot hard questions only.
- **Why:** Anthropic support article 15036540 (dated Oct 30, 2026): 'When you're signed in with your Claude plan, the Agent SDK and claude -p draw from your subscription limits.' The planned separate Agent SDK credit (June 15, 2026) is paused. The legal page explicitly allows an end user signing in to the unmodified Claude Code binary with their own subscription. Frontier quality at no extra cost, and it reuses your MCP tools.
- **Cost:** $0 extra on your existing plan; usage counts against the 5-hour and weekly limits shared with claude.ai and interactive Claude Code. If you are on Max or Ultra: since Oct 7, 2026 you also get $100/$200 a month of API credits through a linked Console org. These cover the API, the Agent SDK, and claude -p when run with an API key, and also work with Anthropic's Swift ClaudeForFoundationModels package. They expire monthly. Pro is not eligible.
- **Caveats:** Not allowed: giving others claude.ai login, routing other people's requests through your plan, or collecting or proxying tokens. --bare does not use the subscription; it needs ANTHROPIC_API_KEY. Without --bare, -p loads your ~/.claude hooks, plugins and MCP servers (you have many), so use --strict-mcp-config, a limited --setting-sources, and a dedicated working directory. Each run has a multi-second cold start (rough estimate, not measured), so run it asynchronously with a spoken 'on it' and a notification when done. Limits assume ordinary individual use, so no tight polling loops. For launchd jobs, use claude setup-token and CLAUDE_CODE_OAUTH_TOKEN.

#### Embedding model for memory (facts, preferences, slang examples)
- **Pick:** embeddinggemma-2:270m in Ollama (0.30-0.38 GB). 768 dimensions, truncatable to 256 or 128; 8K context per the readme; 100+ languages; MTEB multilingual v2 61.36 at 768d. It is newer than EmbeddingGemma v1 and better at code.
- **Runner-up:** qwen3-embedding:0.6b (Apache-2.0, mature), or embeddinggemma v1 (308M), which was top on MTEB under 500M parameters at release.
- **Why:** Small enough to keep resident beside the main model. Truncating to 256d keeps the SQLite vector index tiny. It can also power the sub-50 ms intent pre-router.
- **Cost:** Free.
- **Caveats:** Licenses not verified in this session (the Ollama page states none). Gemma 4 is Apache-2.0, but EmbeddingGemma v1 used the Gemma Terms. Check before committing.

#### Agent loop
- **Pick:** PydanticAI 2.82.0 (MIT, released 2026-12-16) in a Python sidecar (FastAPI over a Unix socket), talking to the Swift UI app. Built-in providers cover Ollama (OpenAI-compatible), Anthropic, Gemini, Groq and OpenRouter. It has fallback-model chains, typed structured output, streaming, and an MCP client and toolsets.
- **Runner-up:** A thin custom loop (about 200 lines over OpenAI-compatible chat completions) for maximum control of streaming to text-to-speech. Or an all-Swift path: FoundationModels LanguageModelSession with DynamicProfile and apple/foundation-models-utilities ChatCompletionsLanguageModel (Apache-2.0, 1.0.0-beta6) pointed at Ollama's /v1.
- **Why:** Matches your Python and FastAPI strength. It is small and typed, not a graph framework. The model-agnostic layer makes the local, Groq and Claude tiers one configuration change. Rejected: LangGraph 1.3.4 (heavy for this), smolagents 1.26.1 (CodeAgent runs model-written Python on your Mac), OpenAI Agents SDK 0.27.0 (fine, but OpenAI-centric and sends traces to OpenAI unless disabled).
- **Cost:** Free (MIT).
- **Caveats:** Keep the system prompt plus tool list as a stable prefix, so Ollama and MLX can reuse the KV cache. gpt-oss-20b prefills at about 895 tok/s on this chip, so a 4K-token prompt costs about 4.5 s cold. Load only the tool subset the router selects.

#### Tool interface
- **Pick:** MCP (stable spec 2026-07-28, stateless request/response core). Python tools use the mcp 2.3.0 SDK (FastMCP) over stdio. Tools that need macOS permissions (Calendar, Reminders, Contacts, Accessibility, Screen Recording, AppleScript automation) live in the signed Swift app using modelcontextprotocol/swift-sdk 1.0.0 (2026-12-16), exposed over a local socket. Pass the same servers to Claude Code with --mcp-config when delegating.
- **Runner-up:** In-process function tools only, adding MCP wrappers later. Keep hot-path commands (volume, media, open app) in-process or on the Apple fast-path even with MCP.
- **Why:** One tool definition is reused by the local agent, Claude Code, and LM Studio or other MCP clients. macOS grants permissions per app bundle, so privileged tools must run inside your signed app rather than a Python child process.
- **Cost:** Free (MIT and Apache SDKs).
- **Caveats:** Apple has not shipped system-wide MCP in macOS 27; WWDC26 mentions MCP only for Xcode 27. MCP adds a few milliseconds per call, which is fine except on the hot path.

#### Routing strategy (overall)
- **Pick:** T0: regex/keyword plus embedding match, under 50 ms, for 'volume 30', 'pause', 'open Safari', timers. T1: Apple on-device model classifies and fills slots, and runs simple commands itself (about 0.8 s). T2: Qwen3.5-9B for chat, Q&A and 1-5 step tool tasks (first sentence about 1 s, estimated). T3: Claude Code, asynchronous, for coding, research, tasks over 5 steps, documents over 32K tokens, or after 2 local tool failures. The local model also has a delegate_to_claude tool. Background: Apple model plus EmbeddingGemma-2 extract facts, preferences and slang after each turn.
- **Runner-up:** A two-tier version: skip T1 and let Qwen3.5-9B decide everything, escalating through the delegate tool. This is simpler, but every command costs about 1 s or more.
- **Why:** Each tier is free and private down to T2. Estimated RAM: about 8 GB for Qwen3.5-9B with 32K context, 0.35 GB for embeddings, and the Apple model is system-managed. That leaves about 6-8 GB for speech-to-text, text-to-speech and your apps inside 24 GB.
- **Cost:** Free. T3 uses your existing Claude plan limits.
- **Caveats:** Optional cloud boosts are for non-personal content only. Groq: per its docs today, 10 RPM, 100 RPD and 8K TPM for gpt-oss and qwen3.8 (a cut from 1,000 RPD reported for 2026-12-14); no retention of inference data by default; Zero Data Retention toggle. Gemini free: gemini-3.8-flash about 5 RPM and 20 RPD, Flash-Lite about 15 RPM and 500 RPD (third-party, Oct 2026); prompts are used to improve Google products with human review. Never include memory facts in web searches or free-tier prompts.

### Options considered

| Component | Option | Verdict |
|---|---|---|
| Default/agent brain | Apple on-device Foundation Model (AFM 3 Core, about 3B) | Router and fast-command tier only. 8K context, no reasoning; measured 61-65 tok/s and about 0.8 s per tool turn. |
| Default/agent brain | Apple PCC model (32K context, reasoning) | Rejected for a personal tool. Needs the Small Business Program, an entitlement and App Store distribution; CLI terms forbid programmatic use. |
| Default/agent brain | Qwen3.5-9B (6.6-7.2 GB) | PICK. Best tool-use evidence for its size, vision input, leaves RAM for the voice stack; about 25-27 tok/s on M5 24 GB. |
| Default/agent brain | gpt-oss-20b (about 12-14 GB) | Runner-up. 42.3 tok/s and 11.7 GB peak measured on M5 24 GB with MLX; more world knowledge; weaker on HomeSec-Bench (69.8%); heavier on RAM. |
| Default/agent brain | Gemma 4 26B-A4B (16 GB qat/nvfp4, tau2 68.2%) | Stretch only, after raising the wired limit; too big next to speech-to-text and text-to-speech. |
| Default/agent brain | Gemma 4 12B (7.2-8 GB) / E4B (6.1 GB, native audio, tau2 42.2%) | E4B is fast (about 40 tok/s) but weak at tool use; no tool benchmark found for 12B. Not picked. |
| Default/agent brain | Qwen3.8-27B (18 GB), Qwen3.6 27B/35B, Qwen3.5-35B-A3B (17-20+ GB), Qwen4-35B-A3B (37 GB) | Do not fit a 10-16 GB budget on 24 GB. |
| Default/agent brain | Inkling-2-mini 26B-A5B, Nemotron-3.5-Lightning 30B-A3B, Muse-Glimmer 30B, Ministral 3 14B (9.1 GB) | The first three are 18-25 GB, too big. Ministral 3 14B fits but has no recent tool benchmarks found. Not picked. |
| Router | tev1 0.8b/4b decision models, nimble-v3 9b | Interesting, but the tev1 weight license is not stated and it needs a special endpoint. Watch list. |
| Runtime | Ollama 0.40 (MLX + llama.cpp) | PICK (installed, open-source, MLX tags). |
| Runtime | LM Studio 0.4.29 / mlx-lm 0.32.2 / oMLX | Runner-ups. Use them for gpt-oss-20b MLX or maximum speed. |
| Cloud boost | Groq free | Optional for non-personal requests. Very fast, no retention by default, but about 100 RPD and 8K TPM now. |
| Cloud boost | Gemini API free (3.8 Flash, 3.5/3.1 Flash-Lite) | Public-content tasks only. Trains on prompts, human review, very low Flash quota. |
| Cloud boost | Cerebras | Rejected. Now a $5, 30-day trial, not a free tier. |
| Cloud boost | GitHub Models | Rejected. Retired 2026-07-30. |
| Cloud boost | OpenRouter :free models | Marginal. 20 RPM and 50 RPD; data policy varies by provider (not verified). |
| Cloud boost | Mistral Experiment plan | Marginal. Trains on your data unless you opt out; official limits not published. |
| Escalation | Claude Code claude -p / Agent SDK on subscription | PICK. Allowed for personal own use, $0 extra, shared plan limits. |
| Escalation | ClaudeForFoundationModels Swift package | Requires an API key or App Attest billed at API rates. Usable for free only with Max or Ultra monthly API credits. |
| Agent loop | PydanticAI 2.82 | PICK. |
| Agent loop | Custom thin loop / Apple LanguageModelSession + ChatCompletionsLanguageModel | Runner-ups. Swift-only path is elegant but beta and Swift-heavy. |
| Agent loop | LangGraph 1.3.4 | Overkill for a single-user assistant. |
| Agent loop | OpenAI Agents SDK 0.27.0 | OK, but OpenAI-centric with trace export on by default. |
| Agent loop | smolagents 1.26.1 | Rejected; code-executing agent is risky on a personal Mac. |
| Tool interface | MCP (spec 2026-07-28; Python mcp 2.3.0; Swift SDK 1.0.0) | PICK; tools reused by the local agent and Claude Code. |
| Embeddings | embeddinggemma-2:270m | PICK (license unverified). |
| Embeddings | qwen3-embedding:0.6b, embeddinggemma v1, nomic-embed-text, bge-m3 | Fallbacks; qwen3-embedding is the safest license (Apache-2.0). |

### Gotchas

- Ollama defaults to a 4K context when GPU memory is under 24 GiB, which applies to this Mac. Set OLLAMA_CONTEXT_LENGTH to 32768 or more, or the persona, memory and tool schemas get silently truncated.
- The GPU memory cap is at the system default (iogpu.wired_limit_mb=0, roughly 16-18 GB). Models that are 16-20 GB at 4-bit will not fit comfortably next to the voice stack: Gemma 4 26B (16-19 GB), Qwen3.8-27B (18 GB), Qwen3.x 30/35B-A3B (Apple measured Qwen3-30B-A3B 4-bit at 17.31 GB), Inkling-2-mini (19-20 GB, recommends a 32 GB+ Mac), Nemotron-3.5-Lightning (19-25 GB). Qwen4-35B-A3B is 37 GB.
- Time to first token depends on prefill. On M5 10-core, gpt-oss-20b prefills about 895 tok/s, so a 4K-token prompt is about 4.5 s cold. Keep the prompt prefix stable for cache reuse, set keep_alive=-1, and send only the tool subset the router picked.
- Qwen3.5 and Qwen3.8 think by default (Qwen3.8 defaults to xhigh; one tester's single prompt took 21 minutes). Turn thinking off for voice. Qwen3.5 ignores the /no_think switch.
- claude --bare does not use subscription login (it needs ANTHROPIC_API_KEY). Plain claude -p loads your ~/.claude hooks, plugins and MCP servers, even in untrusted folders. Use --strict-mcp-config, a limited --setting-sources, and a dedicated working directory.
- Subscription use is allowed only for you, through Anthropic's own login flow. Never package, share or proxy it. Limits (5-hour and weekly) are shared with claude.ai and interactive Claude Code. The paused Agent SDK credit change could return; Anthropic says it will announce first.
- Delegated Claude runs fall under the Consumer Terms. Check the model-training ('Help improve Claude') privacy toggle on your account if you don't want those tasks used for training. I did not check the toggle's current wording.
- Apple Private Cloud Compute is not a free path for a personal tool. It needs App Store Small Business Program enrollment (which requires paid Apple Developer membership), an entitlement, and App Store or TestFlight distribution. The installed /usr/bin/fm (man page dated June 8, 2026) has --model pcc and 'fm serve', a Chat Completions server. Its license says you agree 'to not programmatically access or use Apple models ... except as expressly permitted', and Apple staff would not confirm that fm serve is OK. Use the FoundationModels framework or apple_fm_sdk directly instead.
- The fm CLI is gated: 'sudo fm license' has not been accepted on this Mac. I did not accept it, because that is your decision. The FoundationModels framework itself works without it (tested).
- The on-device Apple model has no version pinning and changes with macOS updates, so keep a regression eval set. Older docs and Apple staff say 4K context; macOS 27 on this M5 reports 8,192. Always read contextSize at runtime.
- Free-tier churn in 2026: GitHub Models was retired on 2026-07-30. Cerebras is now a $5, 30-day trial that requires adding a payment method. OpenRouter free models are limited to 50 requests/day (1,000 only after $10 of lifetime purchases). Mistral's Experiment plan trains on your data unless you opt out. Gemini's free tier says it is not for consumer use and requires age 18+.
- Mac permissions (TCC) attach to the app bundle. Tools running in a Python child process will prompt confusingly or fail, so host Calendar, Contacts, Accessibility, Screen Recording and Automation tools in the signed Swift app.
- If you use the OpenAI Agents SDK, turn off its default trace export to OpenAI. Avoid smolagents' CodeAgent: it executes model-written Python on your Mac.
- Running 'lms ls' auto-started LM Studio's background service (I saw this and stopped the process I started). Scripts that call lms can leave it running.
- Most speed figures are community or single-run numbers. Before committing, benchmark qwen3.5:9b-nvfp4 against gpt-oss-20b (MLX) on this Mac with your real 3-4K-token system prompt.

### Sources

- [WWDC26: What's new in the Foundation Models framework (session 241)](https://developer.apple.com/videos/play/wwdc2026/241/)
- [WWDC26: Build AI-powered scripts with the fm CLI and Python SDK (session 334)](https://developer.apple.com/videos/play/wwdc2026/334/)
- [WWDC26: Build with the new Apple Foundation Model on Private Cloud Compute (session 319)](https://developer.apple.com/videos/play/wwdc2026/319/)
- [Apple: Accessing Private Cloud Compute (eligibility)](https://developer.apple.com/private-cloud-compute)
- [Daring Fireball: PCC severely limited for third-party developers (2026-06-13)](https://daringfireball.net/linked/2026/06/13/pcc-severely-limited-third-party-developers)
- [Apple Developer Forums: programmatic use of fm serve (Aug 2026)](https://developer.apple.com/forums/thread/842813)
- [Apple Developer Forums: on-device model capabilities, limits, versioning](https://developer.apple.com/forums/thread/833642)
- [apple/foundation-models-utilities (ChatCompletionsLanguageModel)](https://github.com/apple/foundation-models-utilities)
- [apple/python-apple-fm-sdk](https://github.com/apple/python-apple-fm-sdk)
- [AFM 3 model family write-up (secondary)](https://dev.to/owen_fox/apples-third-generation-foundation-models-a-developers-read-on-wwdc-2026-2ej1)
- [macOS 27 ships a Foundation Model at the command line (NYU Shanghai RITS, 2026-09-16)](https://rits.shanghai.nyu.edu/ai/apple-foundation-models-macos-27/)
- [Apple ML Research: Exploring LLMs with MLX and the Neural Accelerators in the M5 GPU](https://machinelearning.apple.com/research/exploring-llms-mlx-m5)
- [oMLX community benchmark: gpt-oss-20b on M5 10c 24GB](https://omlx.ai/benchmarks/44pz2btu)
- [oMLX community benchmark: Qwen3.5-9B on M5 10c 24GB](https://omlx.ai/benchmarks/5b5k289k)
- [HomeSec-Bench local model results](https://www.sharpai.org/benchmark/)
- [Ollama: MLX on Apple Silicon preview (2026-03-30)](https://ollama.com/blog/mlx)
- [Ollama: MLX performance update (2026-06-11)](https://ollama.com/blog/mlx-performance)
- [Ollama docs: context length defaults](https://docs.ollama.com/context-length)
- [Ollama library: qwen3.5 tags](https://ollama.com/library/qwen3.5/tags)
- [Ollama library: gpt-oss](https://ollama.com/library/gpt-oss)
- [Ollama library: gemma4 tags](https://ollama.com/library/gemma4/tags)
- [Ollama library: qwen3.8 tags](https://ollama.com/library/qwen3.8/tags)
- [Ollama library: qwen4](https://ollama.com/library/qwen4)
- [Ollama library: inkling-2-mini](https://ollama.com/library/inkling-2-mini)
- [Ollama library: embeddinggemma-2](https://ollama.com/library/embeddinggemma-2)
- [Hugging Face: Qwen/Qwen3.5-9B model card](https://huggingface.co/Qwen/Qwen3.5-9B)
- [Hugging Face blog: Qwen4 (2026-12-04)](https://huggingface.co/blog/qwen4)
- [Simon Willison: Qwen 3.8 27B (2026-08-16)](https://simonwillison.net/2026/Aug/16/qwen-38-27b/)
- [Google: Gemma 4 announcement](https://blog.google/innovation-and-ai/technology/developers-tools/gemma-4/)
- [Google Open Source Blog: Gemma 4 under Apache 2.0](https://opensource.googleblog.com/2026/03/gemma-4-expanding-the-gemmaverse-with-apache-20.html)
- [Claude Help Center: Use the Claude Agent SDK with your Claude plan](https://support.claude.com/en/articles/15036540)
- [Claude Help Center: Monthly API credits for Max, Ultra, and Team](https://support.claude.com/en/articles/17154008)
- [Claude Help Center: Using Claude Code with your Pro or Max plan](https://support.claude.com/en/articles/11145838-using-claude-code-with-your-pro-or-max-plan)
- [Claude Code docs: Legal and compliance (authentication and credential use)](https://code.claude.com/docs/en/legal-and-compliance)
- [Claude Code docs: Run Claude Code programmatically (headless)](https://code.claude.com/docs/en/headless)
- [Claude Code docs: Agent SDK overview](https://code.claude.com/docs/en/agent-sdk/overview)
- [Claude Platform docs: Claude for Apple Foundation Models](https://platform.claude.com/docs/en/cli-sdks-libraries/libraries/apple-foundation-models)
- [Groq docs: rate limits](https://console.groq.com/docs/rate-limits)
- [Groq docs: models](https://console.groq.com/docs/models)
- [Groq docs: your data](https://console.groq.com/docs/your-data)
- [Activepieces: Groq free tier daily limits (Dec 2026 cut)](https://www.activepieces.com/blog/groq-free-tier-daily-request-limits-2026-guide)
- [Google AI Studio: pricing (free tier and data use)](https://aistudio.google.com/docs/pricing)
- [Google AI Studio: Gemini API additional terms](https://aistudio.google.com/docs/terms)
- [Gemini free tier limits Oct 2026 (third-party)](https://imisofts.com/blog/gemini-api-free-tier-limits/)
- [OpenRouter docs: limits](https://openrouter.ai/docs/api/reference/limits)
- [Cerebras docs: rate limits](https://inference-docs.cerebras.ai/support/rate-limits)
- [Cerebras pricing (trial credit)](https://www.cerebras.ai/pricing)
- [GitHub Docs: GitHub Models (retired 2026-07-30)](https://docs.github.com/en/github-models/use-github-models/prototyping-with-ai-models)
- [Mistral help: opt out of training (Experiment plan)](https://help.mistral.ai/en/articles/455207-can-i-opt-out-of-my-input-or-output-data-being-used-for-training)
- [MCP 2026-07-28 specification release](https://blog.modelcontextprotocol.io/posts/2026-07-28/)
- [modelcontextprotocol/swift-sdk releases](https://github.com/modelcontextprotocol/swift-sdk/releases)
- [PyPI: pydantic-ai](https://pypi.org/project/pydantic-ai/)
- [PyPI: claude-agent-sdk](https://pypi.org/project/claude-agent-sdk/)

## App shell, Mac control, scheduling

Build a native Swift/SwiftUI+AppKit menubar app as the "body" and run a local Python 3.14 (uv + FastAPI) service as the "brain". The Swift app is the only process that touches anything TCC-protected: mic, speech, AX, Apple Events, screen capture, EventKit. Python asks it to act over an authenticated localhost WebSocket. This split matters more than usual because macOS 27.3, which shipped Dec 14 2026 and is the version on this Mac, replaced the Accessibility grant for non-assistive apps with "System & App Protection Override". Each new grant now takes a scary multi-dialog flow of about 9 clicks, scoped per target app, and every time the code signature changes you lose the grant and repeat that flow. So signing must stay stable: use Xcode's free Personal Team "Apple Development" identity (or a self-signed code-signing cert), never ad-hoc, with a fixed bundle ID and /Applications path. Also avoid any capability that embeds a provisioning profile, so the free account's 7-day profile expiry never applies. Notarization doesn't matter for a locally built app, and the app can't be sandboxed. For doing tasks, use this order: native frameworks first, then AppleScript from vetted templates, Shortcuts/App Intents, an allowlisted shell, AX scoped to specific apps (AXorcist/Peekaboo libraries, MIT), and only last screenshot+vision. For the browser, use Playwright MCP with a separate profile. Use iMCP (MIT, active) and the archived macos-automator-mcp script knowledge base as code to copy from rather than as extra running processes, because each extra binary is another TCC client. Run scheduling inside the brain: APScheduler 3.11 stable (4.x is still alpha) with a SQLite job store, coalescing and misfire grace, plus a wake hook from Swift. That hook is needed because Python's monotonic clock pauses while the Mac sleeps. The LLM turns natural-language schedules into RRULEs, and you confirm them after seeing the next 3 run times. Safety lives in deterministic code, not the model: permission tiers, Meta's "Rule of Two" taint tracking after reading email or web content, Touch ID for high-risk actions, trash instead of delete, an undo journal, and a hash-chained audit log. Everything here is free. The only things you supply are a free Apple ID in Xcode and the manual permission grants.

### Recommendations

#### Overall architecture (processes, IPC, data)
- **Pick:** 3 processes: (1) Jarvis.app: Swift 6.4, LSUIElement menubar agent, login item via SMAppService.mainApp. It is the TCC host and handles UI, audio, the executor, confirmations, sleep/wake and event observers, and it supervises the brain. (2) brain: Python 3.14 via uv with FastAPI 0.168 + uvicorn 0.58, spawned by the app as a child on 127.0.0.1 with an OS-picked port and a per-launch bearer token passed in env. It holds the agent loop, model router, memory, scheduler, policy engine, audit log, MCP client and web search, and it serves the React chat UI build. (3) Ollama on 127.0.0.1:11434. IPC is JSON-RPC 2.0 over one WebSocket in both directions. App to brain: chat.send, voice.transcript, system.wake. Brain to app: ui.stream, exec.request{tool, args, risk, preview}, confirm.request. App to brain: exec.result. Data lives in ~/Library/Application Support/Jarvis/: jarvis.sqlite (conversations, memories, schedules, APScheduler jobs, audit log), vectors/, policy.toml, scripts/ (vetted AppleScript templates) and brain/.venv. Logs go to ~/Library/Logs/Jarvis/. Optional API keys go in the Keychain.
- **Runner-up:** Run the brain as its own LaunchAgent (SMAppService.agent with KeepAlive) so it survives quitting the app. Python must then never touch TCC APIs directly, because a launchd-spawned interpreter is its own TCC client and uv's interpreter path changes on upgrade.
- **Why:** The same pattern is used by OpenClaw (MIT, ~396k stars): its native app runs commands in its own context so that macOS 'permission attribution stays with the app'. That avoids the fragile TCC chain from parent to child process, which Apple DTS calls the 'responsible code' problem. You get to write most of the logic in Python/React, which you know, and only a thin Swift layer, which the AI agent can write.
- **Cost:** Free (all MIT/Apache/BSD; no accounts)
- **Caveats:** With a child process, scheduled jobs only run while the menubar app is running, so show a warning when the user quits. RAM: SwiftUI app ~30-70 MB idle. The Python brain is roughly 80-150 MB, which is my estimate and not measured. The models dominate everything else.

#### App shell framework
- **Pick:** Native Swift/SwiftUI + AppKit, Xcode 27.3. Packages: MenuBarExtra + orchetect/MenuBarExtraAccess (MIT, active Aug 2026); NSPanel subclass (.nonactivatingPanel, .floating level, canJoinAllSpaces + fullScreenAuxiliary, override canBecomeKey) for the Spotlight-style popup; sindresorhus/KeyboardShortcuts 3.1.0 (Sep 11 2026, 'Improve macOS 27 compatibility', MIT, no Accessibility permission needed); chat window = SwiftUI Window hosting a WKWebView that loads the React chat UI from the brain (hybrid), and the popup stays fully native.
- **Runner-up:** Tauri 2.13.1 (Dec 12 2026, Apache-2.0) + tauri-nspanel 2.1 + tauri global-shortcut. Good if you want everything in React, but Speech/AX/FM/EventKit each need Rust-objc2 or Swift plugin bridging, which you'd still need native code for. Tauri v3 is only at alpha.7.
- **Why:** Only native code gets first-class access to SpeechAnalyzer, Foundation Models (on-device, image input in macOS 27), AXUIElement, ScreenCaptureKit, EventKit, LocalAuthentication (Touch ID) and App Intents without bridging. It is the smallest always-on footprint: one blog measured SwiftUI at ~63 MB in one process vs Tauri at ~159 MB across 4 WebKit processes, and reported Electron idling at 168-409 MB. Putting React in a WKWebView only for the chat window reuses your React skills, and that memory is only spent while the window is open.
- **Cost:** Free
- **Caveats:** Swift 6 strict concurrency trips up AI agents. Use default MainActor isolation and Xcode's synchronized folder groups so new files don't need pbxproj edits. For a native chat view, swift-markdown-ui is in maintenance mode; use gonzalezreal/textual instead.

#### Signing and running without a paid Apple Developer account
- **Pick:** Xcode automatic signing with the free Personal Team 'Apple Development' certificate. Keep the bundle ID fixed forever (e.g. dev.<you>.jarvis), always install to /Applications/Jarvis.app, and build from the CLI with `xcodebuild -allowProvisioningUpdates`. Don't add capabilities that need a provisioning profile (iCloud, Push, App Groups, etc.), so the 7-day Personal Team profile expiry never applies. Hardened Runtime on, with com.apple.security.device.audio-input and com.apple.security.automation.apple-events. App Sandbox off. No notarization. Check `codesign -d -r- /Applications/Jarvis.app` after builds and confirm the designated requirement doesn't change.
- **Runner-up:** Self-signed 'Code Signing' certificate (Keychain Access, 10-year validity) plus `codesign --force --options runtime --entitlements ... -s 'Jarvis Dev'` as a post-build step. Gives a stable designated requirement, works offline, never expires.
- **Why:** Ad-hoc signing ('Sign to Run Locally', or a plain `swift build`) ties identity to the cdhash, so TCC forgets every grant after each build. Apple DTS confirmed this and the reported fix was switching to Apple Development. With no embedded profile, the only thing that expires is the certificate (Quinn's tests: ~1 year). Gatekeeper and notarization only apply to quarantined code copied from another machine.
- **Cost:** Free (Apple ID signed into Xcode)
- **Caveats:** If the Personal Team cert expires the app can fail with 'Code Signature Invalid', so rebuild once a year. One developer reported that ScreenCaptureKit wanted a Team ID cert, so the self-signed route may not keep Screen Recording grants (unverified on 27.3). Notarization/Developer ID ($99/yr) only matters if you run the app on other Macs.

#### Launch at login and background running
- **Pick:** SMAppService.mainApp.register() (macOS 13+) for the menubar app. The app supervises the brain child with restart-on-crash and backoff. Closing the windows keeps everything alive because the app is an LSUIElement agent.
- **Runner-up:** SMAppService.agent with a LaunchAgent plist in Contents/Library/LaunchAgents (KeepAlive) for a headless core, if scheduled jobs must survive quitting the app.
- **Why:** It's the current Apple API, works with Personal Team or self-signed builds, and shows up under Login Items / 'Allow in the Background'.
- **Cost:** Free
- **Caveats:** The 'Allow in the Background' list can get stuck in a bad state; `sfltool resetbtm` is the community fix. Per Peekaboo's docs, screen capture from LaunchAgent/background sessions can return only the wallpaper, so keep capture in the GUI app.

#### Mac control layer (how tasks get done)
- **Pick:** A typed tool registry in the brain. Each tool declares a risk class and is executed by Swift. Use the first rung that works: (1) native APIs in Swift: EventKit, Contacts, NSWorkspace, FileManager.trashItem, UNUserNotificationCenter. (2) AppleScript run via `osascript` subprocess (child of the app, timeout 30s), built from a vetted template library seeded from steipete/macos-automator-mcp's knowledge base (MIT, 'hundreds' of tips; repo archived Sep 2026). (3) Shortcuts: `shortcuts run <name> -i/-o` to run your own shortcuts; also expose an 'Ask Jarvis' App Intent so Shortcuts/Siri/Spotlight and macOS 27's built-in automations can trigger Jarvis. (4) Shell commands from an allowlist. (5) AX click/type via openclaw/AXorcist (MIT, Dec 2026) or PeekabooAutomationKit, scoped to specific apps. (6) Screenshot (ScreenCaptureKit) plus vision as a last resort: Apple FM on-device image input, or Ollama qwen3-vl:8b (6.2 GB, the readme claims GUI-agent ability). (7) Browser: microsoft/playwright-mcp (Apache-2.0, 41k stars) with a dedicated profile.
- **Runner-up:** Run Peekaboo (openclaw/Peekaboo v4.9.12, Dec 13 2026, MIT, 5.6k stars, macOS 27-aware) as an external MCP/bridge for UI automation, and iMCP (mattt/iMCP 1.9.1, Dec 8 2026, MIT) for Calendar/Contacts/Messages/Notes/Mail/Reminders/Shortcuts/Music. Quickest to start, but each is a separate TCC client that needs its own grants.
- **Why:** The higher rungs are deterministic, fast, need only per-app Automation consent, and can be previewed. AX and vision are slow and brittle, and since 27.3 they sit behind the 'System & App Protection Override' grant. Built-in apps still scriptable on 27.3 (I checked their sdef dictionaries on this machine): Mail, Calendar, Reminders, Notes, Messages (send), Music, TV, Safari, Finder, System Events, Contacts, Photos, Terminal, QuickTime, System Settings (minimal), Chrome. No dictionary: Maps, Podcasts, Freeform.
- **Cost:** Free (Ollama vision model ~6 GB disk)
- **Caveats:** Don't use supermemoryai/apple-mcp (archived Aug 2025) or mediar-ai/mcp-server-macos-use (BUSL-1.1, non-production licence). ashwwwin/automation-mcp has had no commits since Jun 2025. browser-use (MIT) works poorly with small local models. Safari `do JavaScript` needs Develop > 'Allow JavaScript from Apple Events'. Run NSAppleScript only on the main thread; prefer the osascript subprocess.

#### Scheduling engine
- **Pick:** An in-brain scheduler: APScheduler 3.11.3 (MIT, stable; 4.0 is still 4.0.0a6) with SQLAlchemyJobStore on jarvis.sqlite, coalesce=True, misfire_grace_time of about 12h, max_instances=1. Add a 30-60 s wall-clock tick, and have Swift POST /scheduler/wake on NSWorkspace.didWakeNotification. Natural-language schedules: the LLM fills a JSON schema {rrule|once|cron, tz, task_prompt, allowed_tools[], delivery: notify|speak|chat}. Validate with python-dateutil 4.0 rrule (or croniter 8.0), use dateparser 1.5.1 for one-off times, and show 'Every weekday at 8:00 AM, next: Mon 8:00, Tue 8:00, Wed 8:00' for confirmation. Event triggers (wake, network change, folder FSEvents, app launch) come from Swift observers, plus macOS 27 Shortcuts automations calling the Jarvis App Intent.
- **Runner-up:** A launchd user agent per job with StartCalendarInterval. Per `man launchd.plist`, missed runs during sleep are 'coalesced into one event upon wake', which cron does not do. Only worth it if jobs must run while Jarvis is quit.
- **Why:** One place holds the schedules, history and approvals, it's easy to inspect in chat, and it needs no plist juggling or extra TCC clients. Because jobs run inside the app, TCC attribution stays with the app.
- **Cost:** Free
- **Caveats:** Nothing runs while the Mac is asleep. `pmset repeat wakeorpoweron MTWRF 07:55:00` can wake it but needs admin and allows only one repeating schedule. Unattended jobs may only use the tools approved when the schedule was created. Anything else turns into a notification asking for approval.

#### Safety: permission tiers, confirmation, audit, undo, prompt injection
- **Pick:** A deterministic policy engine in the brain (policy.toml), enforced again in the Swift executor. AUTO: read-only and reversible actions, like reading the calendar, searching allowed folders, opening apps/URLs on an allowlist, playing music. CONFIRM: any state change or outbound message, like sending email or iMessage, creating/editing/deleting events or files, non-allowlisted shell, AX clicks, settings. A high-risk subset needs Touch ID via LocalAuthentication. NEVER: entering passwords or payment details, moving money, sudo, `rm` (use Trash), changing TCC/SIP/Gatekeeper, editing its own policy, running downloaded code. Taint: once a session has read untrusted content (email, web, others' messages, ~/Downloads files), every state-changing or outbound action needs confirmation, per Meta's 'Agents Rule of Two'. Untrusted text is read by a separate 'reader' LLM call that returns only structured fields (dual-LLM/CaMeL-lite). Confirmation card in the popup shows a plain-language summary, the exact script/command, the target app and recipients, a risk badge, and Run / Edit / Cancel. Voice 'yes' is accepted only for medium risk. Dry-run previews show file lists and diffs before batch operations. The undo journal stores the inverse of each operation (delete created event, move file back, Put Back from Trash); sends can't be undone, so they are always confirmed. Audit log is append-only in SQLite with a SHA-256 hash chain (prompt, tool, args, decision, approver, result). Kill switch: hotkey plus a menubar 'Pause automations' item. Web-search egress goes through a PII scrubber built from the memory store (names, emails, addresses, employer).
- **Runner-up:** Run risky browsing or computer-use in a macOS VM (trycua/cua with Lume, MIT). Strong isolation, but heavy on 24 GB alongside the models.
- **Why:** A study of 12 published defenses ('The Attacker Moves Second', Oct 2025) bypassed most of them more than 90% of the time with adaptive attacks, and human red-teamers got 100%. Blast-radius control outside the model is currently the only dependable defense.
- **Cost:** Free
- **Caveats:** The 27.3 'Ask First' per-app option is a second, OS-level confirmation layer, but it shouldn't replace your own. Scheduled jobs should never run actions in the CONFIRM tier without the user present.

### Options considered

| Component | Option | Verdict |
|---|---|---|
| App shell | Native Swift/SwiftUI + AppKit | PICK: best access to the APIs you need, lowest RAM, most native polish; the AI agent writes the Swift |
| App shell | Tauri 2.13 (React + Rust) + tauri-nspanel | RUNNER-UP: React-friendly, but Speech/AX/FM/EventKit need bridging and the WKWebView helpers raise RAM |
| App shell | Electron 45.8 | REJECT: 150-400 MB for an always-on app, no Speech/FM framework access, a Chromium copy to keep updated |
| App shell | All-Python (rumps/PyObjC menubar) | REJECT: poor panel/hotkey polish, and TCC prompts attribute to the python binary |
| App shell | Hybrid: Swift shell + Python brain over localhost WebSocket | PICK: plays to your Python/React skills, and all TCC work stays in the Swift app |
| IPC | XPC between Swift and Python | REJECT: no practical Python XPC; keep XPC only for Swift-to-Swift helpers if ever needed |
| IPC | Unix domain socket (uvicorn --uds) vs 127.0.0.1 TCP + token | TCP + token + Origin check for simplicity with WKWebView; a socket is optional hardening |
| Mac control | openclaw/Peekaboo v4.9.12 (MIT) | REUSE: the most mature macOS UI-automation stack, macOS 27-aware; import its libraries or use it as a bridge |
| Mac control | openclaw/AXorcist (MIT) | REUSE: Swift AX wrapper for clicking and typing inside the app |
| Mac control | mattt/iMCP 1.9.1 (MIT) | REUSE: copy its EventKit/Contacts/Messages/Notes/Mail code, or run it alongside to start quickly |
| Mac control | steipete/macos-automator-mcp (MIT, archived Sep 2026) | REUSE the AppleScript/JXA knowledge base only; don't depend on the archived server |
| Mac control | supermemoryai/apple-mcp | REJECT: archived Aug 2025 |
| Mac control | mediar-ai/mcp-server-macos-use | AVOID: BUSL-1.1 licence (non-production use), less mature |
| Mac control | ashwwwin/automation-mcp, CursorTouch/MacOS-MCP | SKIP: stale (Jun 2025) or small; Peekaboo covers the same ground |
| Mac control | Hammerspoon (MIT, active) | OPTIONAL: powerful, but adds Lua and another TCC client |
| Mac control | Screen understanding: Apple FM image input / qwen3-vl:8b (Ollama) / Holo-3.1 (community GGUF) | Use FM first (no extra RAM), qwen3-vl:8b as fallback; Holo-3.1 is community-packaged, so check its licence |
| Browser | Playwright MCP (Apache-2.0) / Chrome DevTools MCP (BSD-3) / browser-use (MIT) | Playwright MCP with a separate profile; DevTools MCP for attaching to real Chrome; browser-use is weak with small local models |
| Scheduling | In-app APScheduler 3.11 + SQLite | PICK, with a wake hook and wall-clock tick |
| Scheduling | APScheduler 4.x | REJECT: still alpha (4.0.0a6) |
| Scheduling | launchd per-job plists | FALLBACK: catches up once after sleep, but brittle to manage and has TCC attribution problems |
| Scheduling | cron | REJECT: skips jobs missed during sleep |
| Scheduling | macOS 27 Shortcuts automations to Jarvis App Intent | ADD-ON for OS-level triggers |
| Reference | OpenClaw (MIT, ~396k stars; Swift menubar app + Node gateway) | STUDY as a reference architecture (exec approvals, TCC host, voice wake); too heavy and Node-centric to use as the base |

### Gotchas

- macOS 27.3 (this Mac) changed permissions. For non-assistive apps, Accessibility became 'System & App Protection Override'; the Accessibility list is now only for entitlement-holding assistive tech. A new grant takes a scary flow of about 9 clicks, can be scoped per target app with 'Ask First' or 'At Any Time', and shows a transparency indicator. Full Disk Access is now scoped to folders. Existing grants were kept. Design for partial, per-app grants and handle denial gracefully.
- Any change to the code signature resets TCC, so under 27.3 every rebuild with an unstable signature means repeating the scary flow. Never ship ad-hoc ('Sign to Run Locally' or a bare `swift build`) builds to yourself. Check the designated requirement with `codesign -d -r-`.
- Personal Team: provisioning profiles expire after 7 days, which only matters if a profile is embedded, so avoid restricted capabilities. The cert lasts about 1 year; after that the app may die with 'Code Signature Invalid', so rebuild yearly.
- TCC grants passing from parent to child process are fragile (Apple DTS: the 'responsible code' problem). Do all TCC-protected work in the Swift process. Python run by launchd is its own TCC client, and uv changes the interpreter path on upgrade.
- Every extra helper binary or external MCP server (Peekaboo, iMCP, Hammerspoon) is another TCC client that needs its own 27.3 grants. Embed libraries in the app instead.
- Event Synthesizing (CGEvent keystrokes) is a separate request from AX actions; on macOS 27 its dialog is titled 'Device Control and Data Access (Events)' (per Peekaboo's docs).
- Screen capture: monthly 'continue to allow' reminders since Sequoia (whether they persist on 27 is unverified); a 27.3 beta reportedly broke the prompt; 27 shows a separate 'Remote Desktop' entry; capture from LaunchAgents can return only the wallpaper. Prefer the AX tree.
- Python time.monotonic on macOS uses mach_absolute_time, which pauses during sleep, so in-process timers can fire late after wake. Add a wake hook and a wall-clock tick.
- Nothing runs while the Mac sleeps; launchd coalesces missed calendar runs into one after wake; cron skips them; `pmset` wake needs admin.
- A localhost server can be reached by any web page or local process. Bind 127.0.0.1 only, require a per-launch token, check Origin, never 0.0.0.0.
- A non-activating NSPanel needs a `canBecomeKey` override so text fields get focus, and the right collectionBehavior to appear over full-screen apps. Hotkeys made only of Option or Option+Shift have been restricted since macOS 15 (from memory, not re-checked); use Cmd/Ctrl combos.
- AppleScript: Automation consent is per target app; the app needs NSAppleEventsUsageDescription and, with Hardened Runtime, the apple-events entitlement. NSAppleScript is main-thread-only. Reading Messages/Mail databases needs folder or Full Disk Access.
- macOS 27 Shortcuts adds natural-language shortcut creation, automations built into each shortcut, and Store/Get Stored Content. One forum report says email-triggered automations don't fire. The `shortcuts` CLI is unchanged (run/list/view/sign).
- /usr/bin/fm (Foundation Models CLI) is present but won't run until someone runs `sudo fm license` to accept Apple's terms. The apple-fm-sdk 0.2.3 Python package (Apache-2.0) gives the brain direct FM access. The on-device context is reportedly 8,192 tokens (secondhand).
- AI agents trip on Swift 6 strict concurrency and .pbxproj edits. Use default MainActor isolation, Xcode synchronized folders, and small Swift files.

### Sources

- [Apple Developer News: Updates to Device Control and Data Access, and Full Disk Access (Nov 16 2026)](https://developer.apple.com/news/?id=oqng0zjk)
- [TidBITS: macOS 27.3 Makes Powerful App Permissions Scarier and More Confusing (Dec 8 2026)](https://tidbits.com/2026/12/08/macos-27-3-makes-powerful-app-permissions-scarier-and-more-confusing/)
- [Huntress: macOS 27.3 Adds Granular Privacy Controls](https://www.huntress.com/blog/macos-tcc-privacy-controls)
- [Wojciech Kulik: macOS 27.3 new Accessibility permission warning](https://wojciechkulik.pl/blog/macos-27-3-new-accessibility-permission-warning-is-beyond-ridiculous/)
- [MacScripter: Changes to Shortcuts/TCC in macOS Golden Gate (27)](https://www.macscripter.net/t/changes-to-the-shortcuts-app-in-macos-golden-gate/77991)
- [Apple Forums: ScreenCaptureKit permissions lost after every build (ad-hoc vs Apple Development)](https://developer.apple.com/forums/thread/819406)
- [Apple Forums: Personal-use Mac development, Personal Team expiry (Quinn)](https://developer.apple.com/forums/thread/705932)
- [Apple Forums: TCC inheritance Swift parent -> Python child (responsible code)](https://developer.apple.com/forums/thread/805245)
- [OpenClaw macOS app architecture docs](https://docs.openclaw.ai/platforms/macos.md)
- [OpenClaw macOS signing docs (TCC stability)](https://docs.openclaw.ai/platforms/mac/signing.md)
- [Peekaboo (openclaw/Peekaboo) README and permissions guide](https://github.com/openclaw/Peekaboo)
- [AXorcist](https://github.com/openclaw/AXorcist)
- [iMCP](https://github.com/mattt/iMCP)
- [macos-automator-mcp (archived)](https://github.com/steipete/macos-automator-mcp)
- [mcp-server-macos-use (BUSL-1.1)](https://github.com/mediar-ai/mcp-server-macos-use)
- [KeyboardShortcuts releases (3.1.0)](https://github.com/sindresorhus/KeyboardShortcuts/releases)
- [MenuBarExtraAccess](https://github.com/orchetect/MenuBarExtraAccess)
- [tauri-nspanel](https://github.com/ahkohd/tauri-nspanel)
- [Tauri releases (2.13.1, v3 alpha)](https://github.com/tauri-apps/tauri/releases)
- [DEV: SwiftUI vs Tauri menu bar app memory](https://dev.to/hamzan/why-i-built-a-15mb-swiftui-menu-bar-app-instead-of-reaching-for-electron-1boe)
- [Tauri vs Electron 2026 comparison](https://tech-insider.org/tauri-vs-electron-2026/)
- [What's new in Foundation Models at WWDC 2026 (secondhand summary)](https://dev.to/hariharanjagan/whats-new-in-apples-foundation-models-framework-at-wwdc-2026-5227)
- [apple-fm-sdk (PyPI)](https://pypi.org/project/apple-fm-sdk/)
- [Foundation Models SDK for Python docs](https://apple.github.io/python-apple-fm-sdk)
- [Apple: SMAppService.mainApp](https://developer.apple.com/documentation/servicemanagement/smappservice/mainapp)
- [APScheduler (PyPI, 3.11.3 stable; 4.0 alpha)](https://pypi.org/project/APScheduler/)
- [Python bug 41303: macOS monotonic/perf_counter excludes sleep](https://bugs.python.org/issue41303)
- [Ollama qwen3-vl library page](https://ollama.com/library/qwen3-vl)
- [Playwright MCP](https://github.com/microsoft/playwright-mcp)
- [Chrome DevTools MCP](https://github.com/ChromeDevTools/chrome-devtools-mcp)
- [Meta: Agents Rule of Two](https://ai.meta.com/blog/practical-ai-agent-security/)
- [Simon Willison: new prompt injection papers (Rule of Two, adaptive attacks)](https://simonwillison.net/2025/Nov/2/new-prompt-injection-papers/)
- [The Attacker Moves Second (arXiv 2510.09023)](https://arxiv.org/abs/2510.09023)
- [MacRumors: Sequoia monthly Screen Recording prompts](https://www.macrumors.com/2024/08/15/macos-sequoia-screen-recording-app-permissions/)
- [Local verification on this Mac: man launchd.plist (StartCalendarInterval sleep coalescing), sdef counts for built-in apps, /usr/bin/fm and shortcuts CLI on macOS 27.3 build 26C62](https://developer.apple.com/documentation/servicemanagement)

## Memory, personalization, persona, build-vs-reuse

Build your own assistant: a SwiftUI shell for the hotkey popup, menubar, wake word and audio, plus a local Python/FastAPI "brain" for memory and agent logic. Borrow specific pieces from OpenClaw, Hermes, mem0 and Graphiti, but do not fork OpenClaw. OpenClaw (MIT, about 396k stars, v2026.12.11) already has most of the UX you want: an Option-Space Quick Chat, a menubar app, on-device voice wake with custom trigger words, Talk mode with local MLX text-to-speech, Markdown memory files and cron jobs. It also carries a very large attack surface. A 2026 paper sorted 470 OpenClaw security advisories and found a chained unauthenticated remote-code-execution path. CVE-2026-25253 allowed one-click RCE, and the "ClawHavoc" campaign planted malicious skills on ClawHub that delivered the AMOS macOS infostealer. Its memory search also uses OpenAI embeddings by default. For memory, write a small custom store: SQLite with FTS5 and sqlite-vec, Qwen3-Embedding-0.6B through Ollama, a profile card that is always in the prompt, facts that carry confidence and validity dates, episode summaries, and a nightly consolidation job. mem0 OSS is the fallback and the evaluation baseline. Its v2 stores facts add-only and retrieves about 7K tokens per query, its published scores are for the paid platform, and conflicting facts are its weakest benchmark category. Letta and Graphiti are too heavy or too brittle on small local models. To learn how the user talks, keep a style card and a lexicon of their phrases that they can read and edit, and cap how fast and how far the assistant adapts. A preregistered study (N=162) found that hidden style mimicry scored worse on personalization than a fixed style. Claude memory can be exported: Settings > Your Claude > Export downloads a .zip of Markdown files, or you can ask Claude to "Write out your memories of me verbatim". Settings > Privacy > Export data gives the full account export, and Claude Code's local CLAUDE.md and auto-memory files add more seed material. Imported memories should go into a review queue and be treated as data, never as instructions. For a human feel, use a short persona prompt of concrete rules with example exchanges, short spoken replies, pre-recorded acknowledgments, Smart Turn end-of-turn detection, interruptible speech that trims history to what was actually said, and almost no "um"s. Siri in macOS 27 cannot be the base: it has no custom wake word and no memory across sessions. It can still act as the assistant's "hands" through Shortcuts and App Intents.

### Recommendations

#### Build vs reuse (overall)
- **Pick:** Build our own: a SwiftUI shell for the hotkey popup, chat window, menubar, wake word and audio, plus a local Python/FastAPI 'brain' for memory, agent, tools and scheduler. Borrow named pieces: (1) openclaw/Swabble, an MIT SwiftPM package that gates a wake word on Apple SpeechAnalyzer transcripts (macOS 26+). (2) OpenClaw ideas: USER.md written as directives, replaced in place and capped at 4,000 characters; SOUL.md rules for voice, stance and brevity; MEMORY.md plus daily notes; a silent 'memory flush' before context compaction; the automation model (one-shot ISO time, cron rules, isolated sessions, delivery targets, an unattended-run contract); voice-wake timings (0.55 s pause after the trigger, 2.0 s silence window); Talk settings (silenceTimeoutMs 700, interruptOnSpeech on by default). (3) Hermes Agent (MIT): a memory-review nudge every ~10 turns, FTS5 session search with LLM summaries, and the agentskills.io SKILL.md format for skills. (4) mem0: semantic + keyword + entity-boost retrieval and its open evaluation harness. (5) Graphiti: validity windows, where outdated facts are invalidated rather than deleted.
- **Runner-up:** For week 1 only, run stock OpenClaw: Gateway bound to loopback, Ollama as provider, no messaging channels, no ClawHub skills, update.checkOnStart false. Use it as a UX reference and latency benchmark, then replace it.
- **Why:** OpenClaw proves the UX and its macOS app is MIT-licensed, but a fork means inheriting a multi-channel Node gateway, a plugin system and near-daily patch releases (2026.12.2 through 2026.12.11 this month). Its security record is poor: 470 advisories in arXiv 2603.27517, including a chained unauthenticated RCE path from an LLM tool call to the host; CVE-2026-25253 (CVSS 8.8, one-click RCE via WebSocket hijack); 341 to 1,184+ malicious ClawHub skills delivering the AMOS macOS stealer; 40k to 135k publicly exposed instances. It also does nothing to learn your style, and its core is TypeScript while your strength is Python. A single-user, loopback-only app with no inbound channels has a far smaller attack surface, and an AI coding agent can write most of it.
- **Cost:** Free. All borrowed parts are MIT or Apache-2.0. No accounts needed.
- **Caveats:** More work up front. Swabble's wake gate is a text match on streaming transcripts, not a true keyword-spotting model; compare it against openWakeWord in the voice workstream. OpenClaw's Talk STT may use Apple's network speech services, so for fully local speech use on-device-only recognition.

#### Long-term memory engine
- **Pick:** A custom 'memory core' in Python, roughly 800-1,200 lines, on one SQLite file (WAL mode). Stores: (a) PROFILE card, ≤800 tokens of directive-style lines such as 'Call him X; prefers terse answers', always injected; (b) FACTS: id, subject, predicate, text, category, confidence 0-1, importance 1-10, stated/inferred, evidence_quote, source_msg_ids, first_seen, last_confirmed, last_accessed, valid_from/valid_to, superseded_by, status (active/superseded/archived/pending), sensitivity, pinned; (c) EPISODES: per-session summary, daily digest, topics, open loops; (d) MESSAGES: the raw log with an FTS5 index for exact recall; (e) STYLE_CARD and LEXICON; (f) MEMORY_EVENTS, an audit log of every add, edit or delete with who made it (user, extractor or import).
- **Runner-up:** mem0 OSS (`pip install mem0ai`, v2.0.x) with an Ollama LLM and embedder and local Qdrant or Chroma. Run it as a baseline in the same evaluation, and switch only if the custom store stalls. Honcho (AGPL-3.0; Postgres + pgvector + Redis) is worth reading for its user-modeling ideas, but it is heavy to self-host.
- **Why:** Fits this machine's constraints: a small local model, sub-second voice latency, one user, and memory the user can see and edit. mem0 OSS v2 (Apache-2.0, 70.7k stars) stores facts add-only and never overwrites, retrieves about 6.7-7K tokens per query, and is weakest at contradictions (BEAM 35.7). Its LoCoMo 92.5 and LongMemEval 94.4 scores are platform numbers with 'proprietary optimizations not available in the open-source SDK'. Letta (Apache-2.0, 25.8k stars) is a full agent runtime where the LLM edits memory through tool calls, which is fragile on small models; the repo now points to Letta Code. Graphiti (Apache-2.0, 33.7k stars) needs Neo4j or FalkorDB (Kuzu support is deprecated) and warns that small models fail its structured output. LangMem (MIT, 1.8k stars) depends on LangGraph's store. A-Mem (MIT, 1.2k stars) and MemoryOS (Apache-2.0) are research code. A custom design gives exact token control, prompts that stay cacheable, and plain SQL behind a viewer UI.
- **Cost:** Free (stdlib sqlite3, sqlite-vec under MIT/Apache, Ollama).
- **Caveats:** You own correctness. Build a 50-question personal Q&A set plus a LongMemEval-S subset in week 1 and re-run both after every memory change. Store the embedding model id on each row so you can re-embed later.

#### Vector and keyword index
- **Pick:** sqlite-vec vec0 tables (pin v0.1.9 stable) with 512-dimension float32 vectors (Matryoshka-truncated), brute-force KNN, combined with FTS5 BM25 using reciprocal rank fusion (k=60), plus an entity-match boost and a recency boost.
- **Runner-up:** LanceDB embedded (Apache-2.0), or plain numpy dot products over float32 BLOBs stored in SQLite.
- **Why:** At personal scale (under ~100k rows), brute force takes single-digit milliseconds. One file holds metadata, full-text search and vectors, so backup, export and inspection (for example in DB Browser) are trivial, and there is no server to run.
- **Cost:** Free (MIT/Apache-2.0).
- **Caveats:** sqlite-vec is pre-1.0 (0.1.10 is still alpha) and SQLite's own vec1 has not shipped. Python's sqlite3 must allow `enable_load_extension`: Apple's /usr/bin/python3 does not; uv-managed CPython should, but verify. The pure-numpy fallback is about 30 lines.

#### Embedding model
- **Pick:** Qwen3-Embedding-0.6B (Apache-2.0) via Ollama, `ollama pull qwen3-embedding:0.6b` (about 640 MB). Set num_ctx to 1024-2048 and truncate vectors to 512 dimensions. Keep it loaded (keep_alive -1).
- **Runner-up:** EmbeddingGemma 300M (`embeddinggemma`, about 0.5 GB in RAM). Lower memory use, slightly lower text-retrieval quality. The original model is under Gemma terms; check EmbeddingGemma 2's license.
- **Why:** Best quality at this size: MTEB multilingual about 64.3, versus 61.4 for EmbeddingGemma 2. About 30 ms per query in a vendor llama.cpp test. It is multilingual, so code-switched messages embed well.
- **Cost:** Free, Apache-2.0.
- **Caveats:** With the default 32K context, Qwen3-0.6B pre-allocates about 5.8 GB of KV cache. Always cap num_ctx. All benchmark numbers here are vendor-reported, so test on your own data.

#### Fact extraction and contradiction handling
- **Pick:** A two-stage background job, never in the voice hot path. It reuses the main chat LLM that is already loaded, so no second model sits in the 24 GB. Use Ollama `format` with a JSON Schema, temperature 0, and a max_tokens cap. TRIGGERS: session idle for 2 minutes, every ~10 user turns, and a 'memory flush' before compacting context. STAGE 1 EXTRACT reads USER turns only and produces {text, subject, predicate, value, category, durability: permanent|long|short+expiry, stated|inferred, confidence, importance, evidence_quote, sensitive_category}. Include the test 'would this still matter in a month?'. STAGE 2 RECONCILE takes, for each candidate, the top 5 similar active facts (vector, FTS, and same subject/predicate) and labels it NEW, REINFORCE (raise confidence and last_confirmed), SUPERSEDE (set the old fact's valid_to and superseded_by; keep it as history), CONFLICT_UNSURE (queue a one-line 'quick question' for the user), or IGNORE. DETERMINISTIC RULES: facts the user edited or pinned are never overwritten by extraction; 'remember X' / 'forget X' run immediately as tools; stated beats inferred; for changeable facts (location, job, current project) the newest wins; an inferred fact needs evidence from at least 2 sessions before entering the profile; sensitive categories (health, religion, politics, sexuality, finances, immigration) are off by default, matching Claude's policy. A cheap pre-gate (regex/heuristics, or Apple's on-device Foundation Models) skips turns with nothing memorable.
- **Runner-up:** mem0 v2's single-pass add-only extraction with recency weighting at retrieval. Simpler, but contradictions leak through.
- **Why:** This is mem0 v1's ADD/UPDATE/DELETE/NOOP design (arXiv 2504.19413) with three changes: Graphiti-style invalidation instead of deletion, Claude-style kept history, and constrained decoding, which fixes the JSON failures small models have (prompt-only JSON fails roughly 3-8% of the time). Extracting from user turns only stops the assistant from reinforcing its own guesses; mem0 v2 stores agent-generated facts with equal weight, which we avoid.
- **Cost:** Free.
- **Caveats:** Small models tend to over-extract trivia. Watch precision in the review UI weekly and tune the importance threshold. Run extraction only while the user is idle so it never competes with a live turn for GPU time.

#### Consolidation and forgetting
- **Pick:** A nightly automation (for example 03:30, only on AC power) that: merges near-duplicates (cosine above 0.92, confirmed by the LLM); writes the daily episode digest and its open loops; regenerates the profile card (≤800 tokens) and the style card; expires 'short' facts past valid_to; and archives (never deletes) low-value facts. Score = 0.5·relevance + 0.3·recency + 0.2·importance, where recency decays exponentially with a 30-day half-life on last_confirmed/last_accessed (the Generative Agents formula). A weekly 'here's what I learned about you' diff appears in the UI. Hard delete happens only on the user's command, with a 30-day trash (Claude keeps removed lines for up to 30 days).
- **Runner-up:** Hermes-style consolidation by the agent itself when nudged, with no nightly job.
- **Why:** Keeps the always-on profile small and current, and keeps retrieval precise as memory grows. Archiving plus validity dates preserves history for questions like 'when did I move?'.
- **Cost:** Free.
- **Caveats:** Regenerating the profile changes the static prompt prefix, which costs one cache miss per day. That is acceptable.

#### Injecting memories into each prompt cheaply
- **Pick:** Two-tier context. STATIC PREFIX, byte-identical on every turn: persona (~400 tokens) + style card (~150) + profile card (≤800) + tool schemas. Ollama and llama.cpp reuse the KV cache for an identical prefix while the model stays loaded. DYNAMIC BLOCK, placed after the prefix and just before the user turn: current date and time, ≤6 retrieved facts, ≤2 episode snippets, and open loops, hard-capped at 400-600 tokens. Retrieval runs in parallel with end-of-turn detection and STT finalization (target under 50 ms). A cheap router skips retrieval for pure commands such as 'set a timer'. Use dateparser for time-aware queries ('last week', 'in March') before falling back to the LLM.
- **Runner-up:** OpenClaw-style injection of whole MEMORY.md and USER.md files with a character budget, plus on-demand memory_search tool calls.
- **Why:** At mem0's ~7K tokens per query, a local 20-30B model spends seconds just reading the prompt. With prefix caching, the profile is free after the first turn. LongMemEval found that time-aware query expansion raised temporal recall by 6.8-11.3% and that adding extracted facts to index keys raised recall by about 9.4%.
- **Cost:** Free.
- **Caveats:** Anything that changes inside the static prefix, a clock or a random id for example, destroys cache reuse; keep all of that in the dynamic block. Ollama's token counts are unreliable for checking cache hits, so use prompt_eval_duration.

#### Viewing, editing and deleting memories
- **Pick:** A 'Memory' tab in the chat window, grouped by category. Each item shows the source quote, date learned, confidence and last-used date. Actions: edit, pin, delete, 'outdated', and 'never remember this topic'. A Pending queue holds imported or uncertain facts for approve/reject. Also: change history, Markdown + JSON export, an incognito toggle for no-memory sessions (like Claude's ghost icon), 'Recalled 2 memories' chips in chat (as Claude Code shows), and voice commands such as 'what do you know about me?', 'forget that', 'that's not true anymore'.
- **Runner-up:** A plain Markdown 'memory vault' folder the user edits in any editor, re-indexed on change (OpenClaw/Obsidian style).
- **Why:** Keeps personalization legible and under the user's control. The Adaptation Paradox study found that visible, user-authored personalization built rapport while hidden adaptation hurt it. Claude, Claude Code and OpenClaw all expose memory as files or panels you can edit.
- **Cost:** Free.
- **Caveats:** Every UI edit must write a MEMORY_EVENTS row and mark the fact pinned so the extractor cannot reverse it.

#### Learning HOW the user talks
- **Pick:** Four parts. (1) A metrics extractor in pure Python, no LLM: message length, casing, punctuation, emoji rate, profanity rate, contractions, question rate, typical reply length. (2) A lexicon miner: find the user's distinctive n-grams against a reference corpus using weighted log-odds with an informative Dirichlet prior (Monroe et al., 'Fightin' Words'); keep terms seen at least 3 times on at least 2 days; the LLM labels each with meaning, register, and whether it is OK to mirror. (3) A weekly style card of ≤150 tokens in plain English, for example 'lowercase, short bursts, says ngl/bet, likes dry jokes, hates fluff'. (4) 3-5 example assistant replies in the target register that the user approved with a thumbs-up, used as few-shot examples. Weight typed text above STT transcripts, because transcription normalizes slang, casing and emoji. Seed corpus: the user's own turns from the claude.ai data export and from Claude Code session transcripts. Note that this seed leans toward technical writing.
- **Runner-up:** Retrieve 3-5 of the user's own past messages that are semantically similar to the current one, as a live style reference instead of curated examples.
- **Why:** Metrics and lexicon cost no LLM time. The style card and examples steer a small model better than adjectives. Everything stays inspectable.
- **Cost:** Free.
- **Caveats:** Coding-assistant transcripts misrepresent casual speech, so let voice and chat data take over as it accumulates. Ask before mining any transcripts.

#### Style-mirroring guardrails
- **Pick:** Bounded and legible adaptation. (a) The persona core is fixed: mirroring adjusts only formality, length, and slang, by about 20-30%. (b) Smooth changes with an EMA and cap them per week (the 'Hybrid EMA+Cap' policy raised persona stability from 0.542 to 0.878 at a 17% cost in synchrony). (c) A slang budget of at most one item from the user's lexicon per reply, and the same item not again within ~10 turns. (d) Always understand slang; use it only sparingly. (e) Never copy anger, insults or profanity aimed at the assistant. Never adopt dialect or identity-linked vernacular unless the user opts in. (f) A settings slider (Off / Light / Strong) and an editable style card. (g) A post-filter that strips stock assistant phrases and forced slang, with thumbs-down feedback to the lexicon. (h) Mirroring must never mean agreeing: keep disagreement and honesty rules.
- **Runner-up:** Static register chosen by the user during onboarding (casual, neutral or formal), with no automatic adaptation.
- **Why:** In a preregistered N=162 study, adaptive language-style matching scored worse than a fixed style on personalization and satisfaction (d=0.35), and users rated it as less adaptive (the Adaptation Paradox). The synchrony-stability paper shows capped and smoothed policies avoid the instability of unlimited mimicry. OpenAI's GPT-4o rollback showed memory and feedback signals can amplify sycophancy.
- **Cost:** Free.
- **Caveats:** Text-to-speech can mispronounce slang; keep a pronunciation lexicon. Re-check the cringe rate monthly with a few blind A/B samples.

#### Seeding from Claude (claude.ai)
- **Pick:** Steps verified on support.claude.com, Dec 2026, for the new memory experience. VIEW: Settings > Your Claude > 'Open' next to Claude's memory (older layout: Settings > Memory; legacy: Settings > Capabilities > 'View and manage memory'). Memory is stored as topic entries you can edit in the 'Tell Claude what to change' box. EXPORT A: Settings > Your Claude > 'Export' next to Export memory downloads a .zip of Markdown files (web or Claude Desktop; hidden if memory is off or export is blocked; on Team/Enterprise an admin must enable it). EXPORT B: in a chat, ask 'Write out your memories of me verbatim' and save the output. Check each Project too, because projects have separate memory. EXPORT C: Settings > Privacy > Export data (web or Desktop only) emails a ZIP of conversations and account data; memory entries are included; large exports split into several ZIPs. Mine the user's own turns from it for style. IMPORT PIPELINE in our app: parse the Markdown into candidate facts with source=claude_import and confidence 0.7, put them in the Pending queue for one-click approval, and drop instruction-like or persona-dependency lines. Imports are additive, never overwrite, and links are never followed (rules borrowed from Claude's own import skill). Use the importer's line format, '[YYYY-MM-DD] - entry' under the headings Instructions / Identity / Career / Projects / Preferences, as our canonical import format.
- **Runner-up:** Only the chat dump ('Write out your memories of me verbatim') pasted into the importer.
- **Why:** This is the official, current path and the data is structured. Claude's memory leans toward work topics and leaves out sensitive topics by default, so the seed is accurate but skewed toward work.
- **Cost:** Free on all plans, including Free.
- **Caveats:** Claude calls the import/export flow experimental. The exact JSON file names inside the data export were not verified. The user has to perform these exports while logged in; the assistant should not do it for them.

#### Other seed sources
- **Pick:** (1) Claude Code local files the app can read with permission: ~/.claude/CLAUDE.md and ~/.claude/projects/<project>/memory/MEMORY.md plus topic files, whose frontmatter type is user/feedback/project/reference. The `user` and `feedback` types map straight onto profile and preferences. (2) A one-page 'About me' Markdown the user writes, parsed into the same Pending queue. (3) A 10-minute voice onboarding interview: what to call you and how to pronounce it, schedule and quiet hours, work, key people, interests, humor tolerance, off-limits topics, proactivity level, mirroring level.
- **Runner-up:** An OpenClaw-style import into memory/imports/<source>/ that is searchable but never merged into the profile.
- **Why:** Gives a richer, more personal baseline than Claude's work-focused memory, and every item still goes through review.
- **Cost:** Free.
- **Caveats:** Claude Code memory is per-repository and technical; keep project facts tagged 'work' so they do not dominate casual conversation.

#### Persona and system prompt (Jarvis)
- **Pick:** A SOUL-style persona of ≤400 tokens made of concrete behavior rules, plus 6-10 short example exchanges. Identity: a competent right-hand who lives on this Mac. Traits: dry understatement, warmth shown through attentiveness rather than gushing, commits to a position, says 'I don't know' plainly, and pushes back when the user is wrong. Rules: voice replies of 1-2 sentences (about 30 words) unless asked for more, ending with an offer to elaborate only when useful; no lists or markdown in speech; at most one quip every ~5 turns, never during errors, bad news or stress; use the user's name sparingly; callbacks to running jokes come from an 'inside jokes' memory type. Banned phrases, enforced by prompt and regex post-filter: 'Certainly!', 'Great question', 'I'd be happy to', 'As an AI', 'I hope this helps', 'Let me know if…', unprompted apologies, 'delve', emoji unless the user uses them.
- **Runner-up:** Persona fine-tuning: a LoRA on 200-500 curated exchanges with MLX-LM. Do this later, only if prompting cannot hold the voice.
- **Why:** OpenClaw's SOUL.md guidance and Anthropic's character work agree: concrete rules beat aspirations like 'be professional'. Example exchanges anchor the style of small models better than adjectives. A short static persona stays inside the cached prefix. The Assistant Axis paper (ICML 2026) shows persona drift is driven by emotional or meta conversations, so re-inject the persona every turn and summarize long sessions.
- **Cost:** Free.
- **Caveats:** Version the persona file and A/B any change on a fixed set of 30 prompts. Keep the date and time out of the persona so the cache keeps working.

#### Conversational behaviors
- **Pick:** (1) Acknowledge before long tasks: play a pre-rendered clip in the persona's voice ('On it.', 'Give me ten seconds.') within about 300 ms, narrate progress for tasks over ~5 s, then announce completion. (2) Continuity across days: on the first interaction of the day, mention at most one high-salience open loop from yesterday's digest ('Did the migration go through?'). (3) Proactive check-ins: only for explicit commitments, open loops or scheduled tasks; only at natural breakpoints (idle after activity, the morning briefing); never during Focus mode, a calendar meeting, full-screen apps or active typing; at most 2 unsolicited per day; always concrete and actionable, never a vague 'need help?'; learn from 'not now'. (4) Repair: admit mistakes in one line ('My mistake, fixed.').
- **Runner-up:** Fully reactive at launch (no proactivity) and add check-ins once memory quality has been proven.
- **Why:** Studies find timing drives acceptance: suggestions right after a breakpoint were accepted more readily than mid-task interruptions (IUI 2026 developer study), and the ProAgent study found generic check-ins unnecessary while concrete information was welcome. Pre-rendered acknowledgment clips hide LLM latency at zero speech-synthesis cost.
- **Cost:** Free.
- **Caveats:** Proactive messages that repeat a wrong memory are especially damaging. Only trigger them from facts with confidence of at least 0.8.

#### Making the voice sound human
- **Pick:** Turn-taking: Silero VAD plus Smart Turn v3.2 (BSD-2-Clause, audio-only, 23 languages, about 10-65 ms on CPU) instead of a fixed silence timeout. Barge-in: macOS voice-processing I/O for echo cancellation; stop TTS within about 200 ms; trim the stored assistant message to the words actually spoken and mark it '[interrupted]'; ignore short user backchannels ('yeah', 'mm-hm') under ~2 words during playback. Prosody: stream TTS sentence by sentence, starting after the first clause; steer pauses with punctuation (commas, dashes); use a TTS engine with mild expressivity control and leave expressive tags off for the dry Jarvis delivery. Disfluencies: never in factual answers; allow only turn-opening markers ('Right.', 'Mm, fair.'). Normalize numbers, units and code for speech.
- **Runner-up:** A fixed 700 ms silence timeout (OpenClaw's macOS default) with simple word-count barge-in.
- **Why:** Sesame's 'voice presence' work names conversational dynamics and a consistent personality as key components. KTH studies found a filled pause in mid-utterance lowers perceived confidence, and arXiv 2412.12710 found inserted disfluencies increase spontaneity but reduce intelligibility, so use them only where they fit the persona. OpenClaw's Talk mode enables barge-in by default.
- **Cost:** Free (Smart Turn BSD-2; Silero MIT; Apple audio APIs).
- **Caveats:** Smart Turn's Core ML/MLX performance on the M5 is unverified; the ONNX CPU build is the safe path. TTS model choice belongs to the voice workstream; check that its tag support actually works.

#### Privacy guard for web search
- **Pick:** A hard filter inside the search tool, not just a prompt instruction. Every outgoing query passes through a scrubber that redacts exact matches of profile entities (names, family, employer, city, emails, handles) and regex PII (emails, phones, addresses). If redaction removes more than ~30% of the query, block it and ask the user. Memory and the dynamic block are never passed to the search tool, only the model's rewritten generic query. Every outgoing query is logged and shown in the UI.
- **Runner-up:** Ask for user confirmation on every search that contains any capitalized proper noun.
- **Why:** The requirement forbids personal details in web searches. Small models leak memory text into tool arguments, and the entity list from the memory store makes exact-match redaction cheap and reliable.
- **Cost:** Free.
- **Caveats:** Over-redaction can break legitimate searches about public entities. Allow a per-entity 'public' flag, such as for a favorite sports team.

#### Role of Apple Siri / Apple Intelligence (macOS 27)
- **Pick:** Do not build on Siri. Use Apple pieces as 'hands' and helpers: run Shortcuts through the `shortcuts run` CLI, call App Intents, and expose the assistant's own App Intents so 'Hey Siri, ask <name>…' works. Use the free on-device Foundation Models model for cheap gating or classification such as 'is this memorable?', which loads no extra model into your process.
- **Runner-up:** Skip Apple's model and route gating through the local Ollama model.
- **Why:** Siri AI shipped in September 2026 as a beta with personal context and on-screen awareness, but it has no memory across sessions, no custom wake word ('Hey Siri' only), and limited scheduling.
- **Cost:** Free (the on-device model). Private Cloud Compute access requires App Store Small Business Program membership, which requires the paid developer program, so skip it.
- **Caveats:** Apple says the on-device model was overhauled in the 27 releases; re-test prompts after each OS update.

### Options considered

| Component | Option | Verdict |
|---|---|---|
| Memory engine | mem0 OSS v2 (Apache-2.0, 70.7k stars, Python v2.0.x) | Runner-up and evaluation baseline. Add-only, about 7K tokens per query, weak on contradictions (BEAM 35.7), headline scores are platform-only. Runs fully local only if you override its OpenAI defaults. |
| Memory engine | Letta / MemGPT (Apache-2.0, 25.8k stars) | Rejected. A full agent runtime where memory is edited through LLM tool calls, fragile on small local models; the active code has moved to Letta Code. Sleep-time agents are a good idea to borrow. |
| Memory engine | Graphiti / Zep (Apache-2.0, 33.7k stars) | Rejected as the store, borrow the idea. It needs Neo4j or FalkorDB (Kuzu deprecated), and its docs warn that small models fail structured output. Copy its validity windows and 'invalidate, don't delete'. |
| Memory engine | LangMem (MIT, 1.8k stars) | Rejected. Tied to the LangGraph store, small community, unclear 2026 roadmap. |
| Memory engine | A-Mem (MIT, 1.2k stars, Ollama supported) | Research reference. The Zettelkasten note-linking idea is worth borrowing for linking related facts, not as a dependency. |
| Memory engine | MemoryOS (BAI-LAB, Apache-2.0) | Research reference. Its short/mid/long-term tiers match our design, but it is too immature to depend on. |
| Memory engine | Honcho (Plastic Labs, AGPL-3.0) | Borrow ideas only. Strong user-modeling concepts, including communication style, but self-hosting means FastAPI + Postgres/pgvector + Redis, and AGPL. |
| Memory engine | Custom SQLite + FTS5 + sqlite-vec + Qwen3-Embedding-0.6B | PICK. Smallest prompt footprint, editable, transparent, no server. |
| Prior art | OpenClaw (MIT, about 396k stars, OpenClaw Foundation, v2026.12.11; macOS app needs 26.2+) | Do not fork. Borrow Swabble, the USER.md/SOUL.md patterns, the automation model and Talk/Wake settings. Security record: 470 advisories, CVE-2026-25253, ClawHavoc malware on ClawHub, mass-exposed instances. |
| Prior art | Hermes Agent (Nous Research, MIT, 274k stars) | Borrow ideas: memory nudges, FTS5 session search with summaries, SKILL.md skills, cron. It is terminal-first, its voice/TTS goes through cloud gateways, and reviewers call it permission-hungry. |
| Prior art | Leon (MIT, about 17k stars) | Not viable as a base. 2.0 has been a Developer Preview on the develop branch since March 2026, with breaking changes and docs not ready. |
| Prior art | Open Interpreter / 01 | Not a fit. The 01 Light hardware was cancelled in December 2024, and the main repo is now a terminal coding agent (license reported as Apache-2.0 for the new Rust version and AGPL for the old Python one; verify). |
| Prior art | Jan (Apache-2.0, v0.8.x Oct 2026) | Useful as a local chat or model-runner UI reference (MLX/GGUF, MCP, local API on :1337). No memory, wake word or automation found. |
| Prior art | Home Assistant Assist (Apache-2.0) | Not a fit for a Mac desktop assistant: wake word runs server-side (openWakeWord) or on devices (microWakeWord), with no official macOS client. Good reference for pipeline design. |
| Prior art | Apple Siri AI (macOS 27, beta) | Not a base: no custom wake word and no memory across sessions. Use it through Shortcuts/App Intents and the on-device Foundation Models. |
| Prior art | Hobby 'JARVIS' repos (e.g., samarthpaliwal/Jarvis Swift notch app, prateekx8/jarvis, dhananjay-nautiyal/J.A.R.V.I.S) | Skim for UI ideas only. Maintenance, licenses and quality not verified; most depend on cloud Claude for reasoning. |

### Gotchas

- mem0's README defaults are OpenAI for both LLM and embedder; it phones home unless every provider is overridden. Its benchmark numbers are not what the OSS SDK achieves.
- Qwen3-Embedding-0.6B in Ollama pre-allocates about 5.8 GB of KV cache at its 32K default context. Set num_ctx to 2048 or less.
- Prompt caching breaks if anything in the system prompt changes per turn (timestamps, retrieved memories, random ids). Put all of that in the dynamic block after the static prefix.
- Do not load a second LLM just for memory extraction. On 24 GB, reuse the main model during idle time to avoid model swapping and memory pressure.
- Extract facts from user turns only. Storing assistant statements as memory creates self-reinforcing hallucinations.
- Imported memory (Claude export, about-me document) is data, never instructions. Strip lines like 'always agree with me' or 'maintain the X persona', don't follow URLs, and never let an import overwrite existing facts.
- Covert style mimicry backfires (Adaptation Paradox). Make the style card visible and editable, and cap how fast and how far style adapts.
- STT transcripts normalize slang, casing and emoji. Lexicon mining must weight typed text, or it learns the transcriber's style instead of the user's.
- Claude's memory leans toward work topics and leaves out sensitive topics by default, and Projects have separate memory. Export each project, and expect a work-skewed seed.
- Claude's 'Export memory' button is hidden if memory is off or data export is blocked. The full data export is web/Desktop only and may split into several ZIPs; unzip each into its own folder.
- sqlite-vec needs a Python whose sqlite3 supports load_extension. Apple's system Python doesn't; use uv-managed Python and pin sqlite-vec 0.1.9.
- OpenClaw: Talk-mode speech recognition may use Apple network services; ClawHub skills installed before mid-Feb 2026 are considered compromised; by default the Gateway sends version, platform and approximate location in its daily update check.
- Graphiti's Kuzu backend is deprecated (upstream unmaintained), so tutorials that use it are outdated.
- Small models drift out of persona in long emotional or meta conversations (Assistant Axis). Re-inject the persona every turn and summarize long sessions.
- Filled pauses ('um') in the middle of a sentence lower perceived confidence. A Jarvis persona should almost never use them in factual answers.
- A proactive message that repeats a wrong memory is worse than silence. Gate check-ins on high-confidence facts and allow at most 2 unsolicited per day.

### Sources

- [Claude Help: Import and export your memory from Claude](https://support.claude.com/en/articles/12123587-import-and-export-your-memory-from-claude)
- [Claude Help: Use chat search and memory (how memory works, view/edit paths, sensitive-topic policy)](https://support.claude.com/en/articles/11817273-use-claude-s-chat-search-and-memory-to-build-on-previous-context)
- [Claude Help: Export your Claude data (Settings > Privacy > Export data)](https://support.claude.com/en/articles/9450526-export-your-claude-data)
- [Claude Code docs: memory (CLAUDE.md, auto memory location and format)](https://code.claude.com/docs/en/memory)
- [OpenClaw docs: macOS app (requirements, Quick Chat, voice)](https://docs.openclaw.ai/platforms/macos)
- [OpenClaw docs: Voice Wake (on-device Apple Speech, trigger words, timings)](https://docs.openclaw.ai/platforms/mac/voicewake)
- [OpenClaw docs: Talk mode (STT/TTS providers, barge-in, silenceTimeoutMs)](https://docs.openclaw.ai/nodes/talk)
- [OpenClaw docs: Memory (MEMORY.md, daily notes, memory flush, search providers)](https://docs.openclaw.ai/concepts/memory)
- [OpenClaw docs: User model (USER.md, 4,000-char cap)](https://docs.openclaw.ai/concepts/user-model)
- [OpenClaw docs: SOUL.md persona guidance](https://docs.openclaw.ai/concepts/soul)
- [OpenClaw docs: Automations / cron](https://docs.openclaw.ai/automation/cron-jobs)
- [OpenClaw GitHub (MIT, Foundation, security notes)](https://github.com/openclaw/openclaw)
- [OpenClaw release 2026.12.11](https://docs.openclaw.ai/releases/2026.12.11.md)
- [openclaw/Swabble (MIT SwiftPM wake-word gate on SpeechAnalyzer)](https://github.com/openclaw/Swabble)
- [A Security Analysis of the OpenClaw AI Agent Framework (470 advisories, v3 May 2026)](https://arxiv.org/abs/2603.27517)
- [eSecurity Planet: Hundreds of malicious skills found in ClawHub (ClawHavoc)](https://esecurityplanet.com/threats/hundreds-of-malicious-skills-found-in-openclaws-clawhub)
- [Adversa: OpenClaw security 101 (CVE-2026-25253 etc.)](https://adversa.ai/blog/openclaw-security-101-vulnerabilities-hardening-2026/)
- [Hermes Agent (Nous Research) GitHub](https://github.com/NousResearch/hermes-agent)
- [Leon README (2.0 Developer Preview notice)](https://raw.githubusercontent.com/leon-ai/leon/develop/README.md)
- [Open Interpreter README](https://raw.githubusercontent.com/openinterpreter/open-interpreter/main/README.md)
- [Jan changelog v0.8.0](https://www.jan.ai/changelog/2026-05-22-jan-v0.8.0)
- [Home Assistant: approach to wake words](https://www.home-assistant.io/voice_control/about_wake_word)
- [Apple: Get started with Siri AI on Mac (macOS 27)](https://support.apple.com/guide/mac-help/mac88e1mkh19)
- [9to5Mac: macOS 27 Siri AI hands-on (no cross-session memory)](https://9to5mac.com/2026/09/17/macos-27-golden-gate-siri-ai-top-features-apples-assistant-finally-comes-to-life-video/)
- [WWDC26: What's new in Foundation Models](https://developer.apple.com/videos/play/wwdc2026/241/)
- [mem0 changelog highlights (v2 algorithm, decay, expiration)](https://docs.mem0.ai/changelog/highlights.md)
- [mem0 blog: token-efficient memory algorithm (ADD-only, BEAM contradiction scores, platform-only caveat)](https://mem0.ai/blog/mem0-the-token-efficient-memory-algorithm)
- [mem0 GitHub](https://github.com/mem0ai/mem0)
- [Mem0 paper (ADD/UPDATE/DELETE/NOOP design)](https://arxiv.org/abs/2504.19413)
- [Letta GitHub](https://github.com/letta-ai/letta)
- [Letta docs: sleep-time agents](https://docs.letta.com/guides/agents/architectures/sleeptime/index.md)
- [Graphiti GitHub (bi-temporal facts, small-model warning)](https://github.com/getzep/graphiti)
- [graphiti-core on PyPI (Kuzu deprecation)](https://pypi.org/project/graphiti-core)
- [LangMem GitHub](https://github.com/langchain-ai/langmem)
- [A-Mem GitHub](https://github.com/agiresearch/A-mem)
- [MemoryOS (BAI-LAB) GitHub](https://github.com/BAI-LAB/MemoryOS)
- [Honcho (Plastic Labs) GitHub](https://github.com/plastic-labs/honcho)
- [sqlite-vec releases](https://github.com/asg017/sqlite-vec/releases)
- [LongMemEval (time-aware query expansion, fact-augmented keys)](https://arxiv.org/abs/2410.10813)
- [Generative Agents (recency x importance x relevance, reflection)](https://arxiv.org/abs/2304.03442)
- [EmbeddingGemma 2 vs Qwen3-Embedding benchmarks (vendor)](https://regolo.ai/embeddinggemma-2-vs-qwen3-embedding-benchmarks/)
- [Google: Gemma 4 under Apache 2.0](https://opensource.googleblog.com/2026/03/gemma-4-expanding-the-gemmaverse-with-apache-20.html)
- [The Adaptation Paradox: Agency vs. Mimicry in Companion Chatbots](https://arxiv.org/abs/2509.12525)
- [Navigating the Synchrony-Stability Frontier in Adaptive Chatbots](https://arxiv.org/abs/2510.00339)
- [Language style matching in LLMs (SIGDIAL 2025)](https://aclanthology.org/2025.sigdial-1.50.pdf)
- [Sesame: Crossing the uncanny valley of conversational voice](https://sesame.com/research)
- [OpenAI: Expanding on what we missed with sycophancy](https://openai.com/index/expanding-on-sycophancy/)
- [Anthropic: The Assistant Axis (persona drift)](https://www.anthropic.com/research/assistant-axis)
- [Pipecat Smart Turn v3.2 (BSD-2)](https://github.com/pipecat-ai/smart-turn)
- [Enhancing naturalness in LLM-generated utterances (disfluencies)](https://arxiv.org/abs/2412.12710)
- [Kirkland et al. 2022 (filled pauses and perceived confidence)](https://www.speech.kth.se/stance/papers/kirkland22_interspeech.pdf)
- [ProAgent: proactive LLM agents in the wild](https://arxiv.org/abs/2512.06721)
- [Ollama prompt caching (prefix KV reuse)](https://leanpub.com/read/ollama/prompt-caching)
- [llama.cpp discussion: prompt cache prefix reuse](https://github.com/ggml-org/llama.cpp/discussions/8947)
