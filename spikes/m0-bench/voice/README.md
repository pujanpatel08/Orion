# voice: FluidAudio benchmark (M0, throwaway)

Swift package with one executable, `voicebench`, that measures FluidAudio's speech models on this Mac:
streaming and final speech-to-text, Silero VAD, and the two candidate voices (Phonon 31m, Kokoro-82M).

## Run the full benchmark

```bash
cd spikes/m0-bench/voice
./run_all.sh            # -> ../results/voice.json, WAVs -> audio/tts/{phonon,kokoro}/
```

Run it alone: no other benchmark, Ollama models unloaded, on AC power. `run_all.sh` fetches FluidAudio and
renders the test audio if they are missing, builds in release mode, records machine state (time, `pmset -g batt`,
memory pressure, top 5 CPU processes, models loaded in Ollama) before and after every stage, and runs each stage
in its own process. A previous `voice.json` is renamed to `voice.prev-<time>.json`.

Cold vs warm loads: CoreML caches compiled Neural Engine programs per executable name
(`~/Library/Caches/<name>/com.apple.e5rt.e5bundlecache`). By default `run_all.sh` runs a copy of the binary
under a fresh name, so each stage's `first_load` includes the real first-launch compile and `second_load`
shows a cached load (what every later launch pays). It deletes that fresh cache directory at the end.
`COLD=0 ./run_all.sh` reuses the normal cache instead. Models must already be downloaded (any earlier run does
it); a load that downloads is flagged `included_download: true`.

One stage: `.build/release/voicebench <stage> [--reps N] [--limit N] [--ids c01,o1] [--voices a,b] [--out FILE]`.
`voicebench selftest` checks the WER normalizer without loading models.

## Run under LLM contention

```bash
./run_contended.sh      # -> ../results/voice-with-llm.json, WAVs -> audio/tts-with-llm/
```

Same stages and binary handling as `run_all.sh`, plus `contention.py` (stdlib Python): loads `qwen3.5:9b-nvfp4`
(`num_ctx` 32768, keep_alive 15m), measures its decode tok/s alone (8 requests, before and after), and keeps it
streaming chat prompt 2 back to back while `asr-stream` and `tts-phonon` run (`BUSY_STAGES`), sampling
`memory_pressure` and `ollama ps` every 10 s. Other stages run with Qwen loaded but idle. Qwen is unloaded at the
end; the summary goes in the JSON's `contention` key, and the raw log in `.build/contention/`.

## Files

- `fetch_fluidaudio.sh`: checks out FluidAudio **v0.18.7** (commit `a4a2679`) into `vendor/` (gitignored) and
  removes its one optional prebuilt binary target (the NeMo text normalizer, an xcframework hosted in another
  repo, which SwiftPM would fetch even with the trait off). All FluidAudio sources are unchanged. `Package.swift`
  depends on that checkout with only the `TTS` trait. The equivalent URL pin is in a comment there.
- `utterances.json`: 15 test utterances (12 commands copied from `../eval/commands.json`, 3 with "Orion"),
  over 3 `say` voices: Daniel (en_GB), Samantha (en_US), Reed (en_US).
- `make_audio.sh`: renders them to `audio/*.wav` (16 kHz mono PCM16) with `say` and writes `audio/manifest.json`.
- `Sources/voicebench/`: `AsrBench.swift` (stages a, b), `VadTtsBench.swift` (c, d, e), `WER.swift`,
  `Common.swift` (timing, task_info memory, machine state, WAV I/O), `main.swift` (CLI, JSON merge).

## Stages

| Stage | Model (FluidAudio API) | Measures |
|---|---|---|
| `asr-stream` | Parakeet EOU 120M, 320 ms (`StreamingEouAsrManager(chunkSize: .ms320)`) | Files fed as 320 ms buffers back to back. `final_latency_ms`: last buffer handed over -> `finish()` returns. RTFx, WER. |
| `asr-final` | Parakeet Ultra (`AsrModels.downloadAndLoad(version: .ultra)`) | Per-utterance latency, RTFx, WER. On the 3 "Orion" files also: decode-time vocabulary bias (`setCustomVocabulary`) and CTC 110M rescoring (`VocabularyBoostingSession`), vocabulary `["Orion"]`. |
| `vad` | Silero VAD (`VadManager.processStreamingChunk`) | ms per call for 4096-sample (256 ms, the model's native size) and 512-sample (32 ms) calls. |
| `tts-phonon` | Phonon 31m EN (`PocketTtsSmallManager(model: .phonon31m)`) | Voice list; for 3 en-GB male voices x 5 replies: time to first audio frame (streaming), total time, RTFx. |
| `tts-kokoro` | Kokoro-82M (`KokoroAneManager(version: .v3)`) | bm_george, bm_fable x 5 replies: latency (not streaming, so also time to first audio), RTFx. |

Every stage records `first_load` (separately from warm runs), the first inference, a second load in the same
process, and process memory (`resident`, `phys_footprint` from `task_info`) after each step. Warm stats are
median / p95 (nearest rank) over `--reps` (default 5) repetitions of every item. A voice's first synthesis is
recorded as `first_use_per_voice` and excluded from warm stats (Phonon prefills the voice; Kokoro compiles its
decoder buckets lazily).

## Caveats

- Test audio is synthetic (`say`), only a stand-in for the owner's voice. WER on it says little about real use.
- WER normalization: lowercase, punctuation and apostrophes dropped, digits spelled out (`25` -> `twenty five`,
  `3rd` -> `third`, `7am` -> `seven am`), `okay` -> `ok`. Corpus WER = total errors / total reference words.
- VAD: FluidAudio v0.18.7 ships one Silero export, `silero-vad-unified-256ms-v6.2.1` (not v6.3). A 512-sample
  call is padded to 4096 samples inside FluidAudio, so it costs a full 256 ms inference.
- EOU: the files have almost no trailing silence, so the EOU head rarely confirms; `finish()` is what ends the
  turn, as with push-to-talk. No `rearm()` on raw EOU tokens (FluidAudio notes words after a raw EOU can be lost).
- Memory: `task_info` numbers do not fully count Neural Engine allocations.
- Phonon WAVs are the raw streamed frames (no de-esser), 24 kHz.
