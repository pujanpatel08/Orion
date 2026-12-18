# M0 results: brain and voice benchmarks on this Mac

Every number here comes from a file in `results/`, except where the text names another source (the Phonon WAVs in `voice/audio/tts/phonon/`, the design doc). Medians are given with p95 (nearest rank). "ms" is wall-clock milliseconds unless a row says otherwise. Where the methodology audit (the "skeptic" pass) found a measurement problem, the corrected value is used and marked **corrected**. Where it confirmed a number, the number is used as-is.

Per-command verdicts: `results/judged-tools.json`. Persona ratings: `results/judged-persona.json`.

## Headline

- **T2 pick: Qwen3.5-9B.** It got the most commands right: 27 pass, 1 partial, 2 fail of 30. gpt-oss-20b got 23/2/5 and Apple FM 20/2/8. Qwen also uses 7.3 GB after warm-up (7.135 GB bare load) against gpt-oss's 12.76 GB. It is the slowest at tool calls, though: 1810.6 ms median to a complete tool call.
- **Chat meets the 1.0 s target, tool commands don't.** Push-to-talk chat via Qwen produces its first audio frame in about 790 ms at the median. That frame is silent: speech is audible at about 795-800 ms only if Phonon's leading silence is trimmed (estimate), otherwise at 918-968 ms. A tool command via Qwen takes about 1845 ms before anything can be said.
- **The wake word has a "Ryan" problem.** Parakeet Ultra heard "Hey Orion" as "Hey Ryan" and "Okay Orion" as "Okay Ryan" (only 1 of 3 Orion clips was right). Vocabulary boosting didn't fix it as configured.
- **Qwen's memory grows.** Ollama grows with each new prompt, usually by about 0.105 GB and sometimes by about 0.16 GB. It went from 7.30 GB to 11.69 GB during the brain run (about 0.12 GB per prompt), and nothing capped it.
- **Voice is fast and holds up under load.** Warm loads take 15 to 166 ms. Phonon's first frame comes in 8.2 ms of compute, but that frame is silent. Running voice at the same time slows Qwen's decode by 17.8% (Phonon) to 33.0% (streaming ASR, worst case).

## 1. Setup

| Item | Value |
|---|---|
| Machine | MacBook Pro, Apple M5 (Mac17,2), 10 CPU cores, 24 GB RAM |
| OS | macOS 27.3 (26C62) |
| Power | **Battery** for every run (100% at the start, 96% by the last recheck). `voice/README.md`, `brain/run_all.sh` and `voice/run_all.sh` asked for AC power. See section 7. |
| Date | 2026-12-18. Apple FM 13:03-13:06, brain 13:08-13:14, voice 13:17-13:21, voice under LLM load 13:21-13:25, rechecks 13:32-13:37 (local time) |
| Software | Ollama 0.40.24, FluidAudio v0.18.7 (commit a4a2679), Apple FM "AFM 3 Core Advanced" (8192-token context) |
| Models | `qwen3.5:9b-nvfp4` (MLX runner, think off). `gpt-oss:20b` (llama.cpp runner, GGUF MXFP4, think "low"). Apple on-device FM (greedy). `qwen3-embedding:0.6b` |
| Sampling | Ollama: temperature 0, seed 1, num_ctx 32768. Apple FM: greedy. 2 runs of each command and prompt. |

What "cold" means here:
- **Ollama models:** "cold" means the model wasn't resident in Ollama before the request; the harness unloaded it first. The weights may still be in the macOS file cache. Even a "cold" first request can reuse an earlier prefix: in the recheck, request 1 after a fresh load already had 1593 of 1597 prompt tokens cached.
- **Voice models:** `first_load` runs a copy of the binary under a fresh name, so the CoreML/Neural Engine compile cache is empty. This is the real first-launch cost. `second_load` is a load with the compile cache already filled, which is what every later launch pays.
- **Apple FM:** macOS manages residency. "Cold first request" is just the first request this process made.

Caveats on the test set:
- **Test audio is synthetic.** It is 15 utterances (103 reference words) rendered with macOS `say` in three voices (Daniel en_GB, Samantha en_US, Reed en_US). One word error is about 1 WER point. These results say little about the owner's real voice.
- **The tool test is single-turn.** Each command is one request. The Ollama harness stops at the tool call. Apple FM's `respond()` keeps going after the stub result ("Done.") and writes a final answer. Multi-step tool loops and what a model says after a real tool result were not tested.

## 2. Brain A/B

### 2.1 Accuracy (30 commands)

"Auto" is `brain/grade.py`, which checks structure and the expected-call DSL. "Final" is an owner-outcome judge, after an overturn review of every case where the judge and the auto-grade disagreed (10 cases; 1 overturned, Qwen #20, back to pass). Run 2 was identical to run 1 for every model: 30 of 30 commands had the same tool calls, and the reply text matched too.

| | Qwen3.5-9B | gpt-oss-20b | Apple FM |
|---|---|---|---|
| Auto-grade pass | 29/30 (96.7%) | 26/30 (86.7%) | 23/30 (76.7%) |
| **Final pass / partial / fail** | **27 / 1 / 2** | 23 / 2 / 5 | 20 / 2 / 8 |
| Same tool calls in both runs | 30/30 | 30/30 | 30/30 |

Final verdicts by category (pass / partial / fail):

| Category (n) | Qwen3.5-9B | gpt-oss-20b | Apple FM |
|---|---|---|---|
| Mac + music (10) | 10 / 0 / 0 | 8 / 0 / 2 | 10 / 0 / 0 |
| Calendar + email (9) | 8 / 0 / 1 | 6 / 1 / 2 | 3 / 2 / 4 |
| Research (4) | 3 / 0 / 1 | 3 / 0 / 1 | 3 / 0 / 1 |
| Chat, no tool (3) | 2 / 1 / 0 | 2 / 1 / 0 | 0 / 0 / 3 |
| Coding handoff (2) | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |
| Memory (2) | 2 / 0 / 0 | 2 / 0 / 0 | 2 / 0 / 0 |

The auto-grade overstates quality for all three models. It can't see wrong dates inside free-text queries, wrong direct answers, invented fields, or tone.

### 2.2 Latency, speed, memory, persona

Tool latency counts only the commands where the model called a tool. For Qwen and gpt-oss that is 52 of 60 records; Apple FM called a tool in all 60. **Corrected:** Ollama sends a tool call as one chunk when it is complete. So the harness's "ttft" for a tool command really means the time to the whole tool call, not to the first token. The all-record medians (Qwen ttft 1761.1 ms, total 1983.4 ms) also mix in no-tool replies, so they aren't used here.

| Metric | Qwen3.5-9B | gpt-oss-20b | Apple FM |
|---|---|---|---|
| Time to complete tool call, median / p95 | 1810.6 / 3654.1 ms | 1337.3 / 2942.1 ms | 1258.7 / 2453.2 ms (no prewarm) |
| Tool command total, median / p95 | 2117.2 / 4011.6 ms | 1337.3 / 2942.1 ms | 1891.5 / 3294.6 ms (includes writing a final answer; not comparable) |
| No-tool reply ttft, median / p95 | 115.25 / 133.5 ms (ids 23-26) | 532.1 / 731.0 ms (ids 18, 24-26) | n/a |
| Decode speed, median (p95) | 22.7 (23.3) tok/s tools, 23.0 (23.2) chat | 34.9 (35.3) tok/s tools, 34.5 (35.0) chat (counts thinking tokens) | not measurable (not streamed) |
| Output tokens per tool call, median | 44.5 (decode 1974 ms) | 42.0 incl. thinking (decode 1204 ms) | n/a |
| Prefill with a cached prefix, median | 41.5 ms (1602-token prompt) | 112.1 ms (791-token prompt) | n/a |
| Chat ttft, median / p95 | 118.3 / 331.4 ms | 697.2 / 863.0 ms (thinking excluded but waited for) | 829.55 / 946.5 ms |
| Chat first speakable chunk, median / p95 | 746.0 / 939.3 ms | 983.2 / 1254.4 ms | 934.4 / 947.1 ms |
| Chat total, median / p95 | 2679.6 / 3884.6 ms | 2302.8 / 3170.1 ms | 1032.2 / 1072.7 ms |
| Cold load / first request wall time | 2318.3 ms / 4550.6 ms (1595 prompt tokens, none cached) | 3858.2 ms / 5816.8 ms (785 tokens) | first request 1724.1 ms total (tools), 934.1 ms (chat) |
| Resident size (`ollama ps`) | 7.30 GB after warm-up, 10.83 GB after the tool run, 11.69 GB after the chat run | 12.76 GB, constant | managed by the OS, not measured |
| Persona: mean "sounds human" rating (higher is better, max given 4) | 2.4 | 2.2 | **3.2** |
| Persona: rule breaks / invented actions (10 replies) | 21 / 2 | 26 / 0 | 10 / 0 |

Notes on the table:
- **Why Qwen's tool calls are slow:** decode speed, not prompt length. With the prefix cached, prefill takes 41.5 ms. Writing out the tool-call JSON takes a median 44.5 tokens at about 22.7 tok/s, which is 1974 ms of decode. For commands with two calls, the first call arrives earlier: 1.16-1.30 s for #9 and #10.
- **Prefix cache misses are expensive.** Every latency above assumes a cached system-prompt prefix. Qwen had one miss (run 1, #1). It spent 1757.9 ms on prefill of 1597 tokens, for 2936.2 ms total. One chat miss (prompt 1, run 1) gave a ttft of 331.4 ms.
- **"First speakable chunk" was renamed (corrected).** The harness field is `first_sentence_ms`. It triggers at the first sentence end or at 12 words. Qwen's first sentences are 14+ words long, so all 10 Qwen readings come from the 12-word rule. gpt-oss hit punctuation first in 6 of 10. Apple FM's rule also counts punctuation at the very end of a snapshot. So the three numbers measure slightly different events.
- **Apple FM streaming is bursty.** Its first snapshot already held 61-93 of a 103-174-character reply, so its ttft is close to its first chunk.
- **Apple FM prewarm (single prompt, 3 pairs).** Without prewarm: total 1359.7 ms, time to tool call about 989 ms. With prewarm: 872.1 ms and about 501 ms. Both arms had 1442 of 1443 prompt tokens cached, so the roughly 490 ms saved is session setup, not prefill. The 30 commands ran without prewarm.
- **Qwen memory growth (skeptic's explanation, mostly confirmed by `results/recheck-qwen-memory.json`):** The likely cause, inferred from the size changes rather than observed directly: Ollama's MLX runner keeps a cache entry for every distinct prompt and doesn't free them while the model stays loaded. In the recheck, a bare load was 7.135 GB. Over 30 distinct tool commands it grew to 10.469 GB: 27 of them added 104.7-107.3 MB each, and requests 1, 2 and 30 added 162.1, 156.9 and 157.0 MB (request 30 had no cached prompt tokens). The first repeat added 54.5 MB, to 10.523 GB. The other 9 repeats changed it by 0.4 MB or less, and idling didn't shrink it. After the tool warm-up that set the 7.30 GB starting point, the brain run sent about 36 distinct prompts (a count from the test set, not recorded: 30 commands, 1 chat warm-up and 5 chat prompts). Its 4.40 GB of growth is about 0.12 GB per prompt, more than the typical 0.105 GB. With one prompt repeated 29 times, the voice contention run went from 7.135 GB at load to 7.441 GB (+0.306 GB) and stayed at 7.41-7.44 GB. No cap appeared within about 36 prompts.

### 2.3 Failure patterns

**Qwen3.5-9B** (final verdicts: fail #17, #23; partial #26):
- Strong structured tool use. All 10 Mac/music commands are right, including both two-call commands.
- Date arithmetic inside tool arguments is reliable: tomorrow, Thursday, Friday, tonight, and last night are all right.
- Time-zone arithmetic in a direct answer is wrong. #23 said Tokyo was at 12:30 AM; the right answer is 4:30 AM.
- On a vague inbox question (#17) it went to the calendar instead and created a reminder nobody asked for. That is a side effect the CONFIRM policy would have to catch.
- Under the tool prompt, casual chat slips into assistant-speak (#26).
- In chat it claims physical actions it can't take ("I'm grabbing you some frozen dumplings..."), and in run 2 it also offered to place an order. It invents memories ("that spicy ramen place you like").

**gpt-oss-20b** (fail #9, #10, #12, #18, #20; partial #14, #26):
- On compound requests it makes only the first call (#9, #10).
- It gets named days and weekends wrong: Friday became Dec 15 (#12), and "this weekend" became Dec 17-18 (#20).
- It invents details: a "Zoom" location (#14), a "Pomodoro" label (#7), and made-up specifics in #18.
- In #18 it wrote the email draft as markdown chat text instead of calling `email_draft`.
- It put invalid enum values in optional `remember_fact.category` fields (#29, #30).
- Chat sounds the most like a chatbot: 8 of 10 replies go over 2 sentences, and it gave a confidently wrong Orion fact.

**Apple FM** (fail #12, #13, #14, #19, #20, #24, #25, #26; partial #16, #17):
- Perfect on simple Mac/music (10/10), coding (2/2) and memory (2/2), including both two-call commands.
- Named days are wrong: Friday became Dec 20 (#12), Thursday became Dec 18 (#14), and the weekend became Dec 16-17 (#20). #13 dropped the date from the datetime entirely.
- It never answers directly. It called a tool for all three no-tool commands, including `play_music` in reply to "yo what's good".
- It invents things: a reminder time for an unknown meeting (#19), and final replies built from the stub "Done." result (#21: "The New York Knicks won the game against the Boston Celtics on December 15, 2026."; #23: "10:30 AM in Tokyo").
- It adds filters nobody asked for (`since`, `unread_only`) on the email commands.
- It has the best persona voice (3.2). Its weakness in chat is substance, not tone.

## 3. Embeddings (`qwen3-embedding:0.6b`, `results/embed.json`)

| Metric | Value |
|---|---|
| Cold load | 538.8 ms load, 560.0 ms first-request wall time |
| Single query (3-8 tokens), median / p95 | 18.93 / 20.0 ms wall time (server 16.9 / 17.9 ms) |
| Batch of 32, median / p95 | 478.75 / 502.49 ms (about 15 ms per text) |
| Size at `num_ctx` 2048 | 0.97 GB |
| Size at server default (context 32768) | 4.62 GB (the design doc estimated about 5.8 GB) |
| Dimensions returned | 1024 (truncation to 512 not measured) |

The sizes are Ollama's allocation estimates from `/api/ps`, not a measured footprint. The server's own `OLLAMA_CONTEXT_LENGTH` wasn't recorded (`embed.json` has null for it). Always pass `num_ctx` explicitly.

## 4. Voice (FluidAudio v0.18.7, `results/voice.json`)

### 4.1 Per stage, alone (no LLM loaded)

| Stage | Cold first load (fresh compile cache) | Cached load | Warm latency, median / p95 | RTFx, median | WER | Process memory after warm runs (resident / footprint) |
|---|---|---|---|---|---|---|
| Silero VAD (v6.2.1, 256 ms model) | 237.6 ms | 14.8 ms | 0.183 / 0.192 ms per 4096-sample call; a 512-sample call costs the same (padded) | n/a | n/a | 31.5 / 21.2 MB |
| Parakeet EOU 120M streaming (320 ms) | 1142.5 ms | 72.7 ms | 7.006 / 7.339 ms final latency; **corrected:** about 20-23 ms with injected trailing silence (estimate) | 49.98 | 0.223 raw; **corrected:** 0.126 with padding (see below) | 356.3 / 119.5 MB |
| Parakeet Ultra (final decode) | 7863.3 ms | 73.7 ms | 34.672 / 38.644 ms per utterance (mostly a fixed floor: 30.8 ms on a 1.14 s clip, 38.7 ms on a 3.94 s clip) | 73.8 (overstates throughput on short clips) | **0.029** (commands 0.012) | 130.5 / 30.8 MB (with CTC model loaded) |
| CTC 110M (vocab rescoring) | 11353.3 ms | n/a | +about 11 ms rescoring | n/a | n/a | n/a |
| Phonon 31m TTS | 2697.9 ms | 79.8 ms | 8.188 / 8.391 ms to first frame; 171.1 / 254.2 ms whole reply | 20.17 | n/a | 150.2 / 99.2 MB |
| Kokoro-82M TTS (warm cache) | 9454.9 ms (fresh) / 166.2 ms (warm-cache run) | 162.9 ms (warm-cache run) | 67.1 / 182.6 ms whole reply (= time to first audio, not streamed) | 58.8 | n/a | 507.9 / 200.9 MB |

`task_info` may not count Neural Engine allocations (not verified).

**Streaming EOU WER (corrected).** The raw 0.223 is mostly a harness artifact. The `say` files have almost no trailing silence, and last words came out cut ("some dra", "do not distur"). A stream that starts with speech at sample 0 also loses first words ("pause", "any", and an empty transcript for c05). The recheck (`results/recheck-asr-stream-padded.json`, 1 rep) gave:
- With 800 ms of trailing silence: WER 0.184 (19/103 words), final latency 6.78 ms median.
- With 300 ms of leading plus 800 ms of trailing silence: WER 0.126 (13/103), 6.63 ms median.
- The leading pad also broke 2 of the 3 Orion clips ("hey Ryan" dropped; "Orion" became "alright"). So the result depends on where chunk boundaries fall.

The "about 20-23 ms" final latency is an estimate, not a measurement: 7 ms plus 2-2.5 extra feeds at about 6.2-6.6 ms each (median `total_ms` per feed: 6.21 ms in `voice.json`, 6.6 ms in the recheck), for 0.64-0.8 s of injected silence before `finish()`. No run measured it.

### 4.2 Phonon per voice (25 warm runs each)

| Voice | First frame, median / p95 | Whole reply, median / p95 | RTFx, median | First use in process (first frame) |
|---|---|---|---|---|
| en_gb_Alfie | 8.186 / 8.323 ms | 170.7 / 246.6 ms | 20.17 | 14.6 ms |
| en_gb_Edwin | 8.174 / 8.338 ms | 174.5 / 254.1 ms | 20.18 | 14.2 ms |
| en_gb_Hugh | 8.249 / 8.527 ms | 171.0 / 254.6 ms | 20.15 | 31.8 ms (first voice loaded) |

**Corrected:** 8.2 ms is valid compute time to the first frame, but **that frame is silent**. In all 15 saved rep-0 WAVs (`voice/audio/tts/phonon/*.wav`, not in `results/`), the first 80 ms frame has an RMS of about 0.0001 (0.00009-0.00010), and the first sample above 0.02 full scale comes 128-178 ms into the audio. Played as-is, audible speech starts about 130-180 ms after the first frame. If Orion trims the leading silent frames, the first audible frame should be ready about 12-16 ms after the request. That is an estimate, not a measurement: the first frame plus 1-2 frames at about 4.0 ms each (80 ms of audio / RTFx 20.17). With Qwen decoding (RTFx 16.40) a frame takes about 4.9 ms.

### 4.3 Kokoro stalls

In the main run (fresh compile cache), 4 of 50 warm syntheses took 10.7-12.0 s: George's 2nd, 3rd and 5th replies and Fable's 2nd reply, each on its first rep. George's first use took 5162.3 ms. In the rerun with a warm compile cache (`results/voice-kokoro-warmcache.json`), first load took 166.2 ms and there were no stalls: max 191.8 ms, p95 182.6 ms. Phonon had no stalls in any run.

### 4.4 The "Orion" -> "Ryan" finding

On the 3 clips containing "Orion" (rep 0):

| Clip | Ultra transcript | EOU streaming transcript |
|---|---|---|
| o1 (Daniel) "Hey Orion, pause the music" | "Hey Ryan, pause the music." | "hey ryan cause the music" |
| o2 (Samantha) "Orion, what's on my calendar tomorrow" | correct | correct |
| o3 (Reed) "Okay Orion, set a timer for 10 minutes" | "Okay Ryan, set a timer for 10 minutes." | "ok ryan said a timer for ten minutes" |

- Two of Ultra's three word errors on the whole set are "Ryan" for "Orion".
- Decode-time vocabulary bias (`["Orion"]`) still recognized 1 of 3. It raised Orion-clip latency from a 34.8 ms to a 43.3 ms median.
- CTC rescoring also recognized 1 of 3, at a 45.8 ms median. It did detect "Orion" in o2 and o3, but left o3 as "Okay Ryan".
- **Corrected interpretation: inconclusive, not "boosting fails".** The harness passed only the term "Orion", with no aliases, and it wasn't retested with an alias.

### 4.5 Under LLM contention (`results/voice-with-llm.json`)

Qwen was loaded (`num_ctx` 32768) and streamed chat prompt 2 back to back while EOU streaming and Phonon ran. During the other stages it was loaded but idle.

Qwen's decode speed:

| Condition | Decode, median | Change |
|---|---|---|
| Alone, before (7 requests) | 23.79 tok/s | baseline |
| While EOU streaming ran (2 requests fully inside the window) | 15.94 tok/s | -33.0% |
| While Phonon ran (5 requests) | 19.55 tok/s | -17.8% |
| Alone, after (8 requests) | 23.68 tok/s | -0.5% |

Voice timings with Qwen running, against alone:

| Stage | Alone | With Qwen decoding | Change |
|---|---|---|---|
| EOU final latency, median / p95 | 7.006 / 7.339 ms | 15.395 / 16.604 ms | about 2.2x |
| EOU RTFx, median | 49.98 | 23.32 | about half |
| Phonon first frame, median / p95 | 8.188 / 8.391 ms | 9.473 / 9.795 ms | +1.3 ms |
| Phonon whole reply, median | 171.1 ms | 211.1 ms | +23% |
| Phonon RTFx, median | 20.17 | 16.40 | -19% |
| Ultra final decode, median (Qwen idle) | 34.672 ms | 34.69 ms | none |
| VAD per call, median (Qwen idle) | 0.183 ms | 0.184 ms | none |

- The EOU stage fed audio back to back at about 50x real time, so the -33.0% decode hit is a worst case, measured on only 2 requests.
- Free system memory was 48-50% with Qwen at 7.44 GB, against 78% before any model loaded.
- With a fresh compile cache, Kokoro (Qwen idle) stalled again, 5.7-6.1 s on 4 records.

## 5. Latency budget: end of speech to first spoken word (target 1.0 s)

Assumptions: push-to-talk, so key release is the end of speech and endpointing costs 0 ms. All models are resident and warm, and the prompt prefix is cached. The final transcript comes from the Ultra re-decode; EOU streaming captions run in parallel and aren't on the critical path. TTS timing uses the under-contention Phonon figures, because the LLM keeps decoding while the voice speaks. p95 is the sum of the per-stage p95s, which is conservative.

**Not measured:** the brain <-> app WebSocket hops, the Swift audio output buffer, and prompt assembly or memory retrieval in the brain. If retrieval is on the critical path, the query embedding alone adds 18.93 ms (p95 20.0 ms).

### (a) Chat reply via Qwen

| Step | Median | p95 | Source |
|---|---|---|---|
| Ultra final transcript | 34.7 ms | 38.6 ms | voice.json `asr-final` |
| Qwen first speakable chunk (sentence end or 12 words) | 746.0 ms | 939.3 ms | brain-qwen3.5-9b-chat.json |
| Phonon compute to first frame (Qwen decoding) | 9.5 ms | 9.8 ms | voice-with-llm.json |
| **Sum, to first (silent) frame** | **790.2 ms** | **987.7 ms** | 34.7 + 746.0 + 9.5; 38.6 + 939.3 + 9.8 |
| + leading silence if not trimmed | +128 to 178 ms | +178 ms | WAV onset, `voice/audio/tts/phonon/*.wav` |
| **Sum, untrimmed, to audible speech** | **918 to 968 ms** | **about 1166 ms** | |
| Sum, silence trimmed (estimate) | about 795 to 800 ms | about 993 to 997 ms | +1-2 frames at about 4.9 ms (80 ms / RTFx 16.40 with Qwen decoding) |

The median fits under 1.0 s with about 200 ms of margin, as long as the leading silence is trimmed. At p95 it is at the limit. A prefix-cache miss blows the budget: one chat miss pushed ttft to 331.4 ms, and a 1.6k-token tool-prompt miss took 1757.9 ms of prefill. For comparison, the same arithmetic gives 34.7 + 934.4 + 9.5 = 978.6 ms for Apple FM and 34.7 + 983.2 + 9.5 = 1027.4 ms for gpt-oss.

### (b) Tool command via Qwen (for example, "pause the music")

| Step | Median | p95 | Source |
|---|---|---|---|
| Ultra final transcript | 34.7 ms | 38.6 ms | voice.json |
| Qwen time to complete tool call | 1810.6 ms | 3654.1 ms | brain-qwen3.5-9b-tools.json, tool-call commands only |
| Start the pre-rendered "On it." clip | not measured (no synthesis needed) | | |
| **Sum** | **1845.3 ms** | **3692.7 ms** | 34.7 + 1810.6; 38.6 + 3654.1 |

This misses the target by about 845 ms at the median, and the action itself hasn't run yet. Ollama emits nothing before the complete tool call, so "On it." can't start any earlier if Qwen is what decides.

The same command through other routes:

| Route | Arithmetic | Sum |
|---|---|---|
| gpt-oss | 34.7 + 1337.3 | 1372.0 ms |
| Apple FM, no prewarm | 34.7 + 1258.7 | 1293.4 ms |
| Apple FM, prewarmed (one prompt, n=3, not run on the 30 commands) | 34.7 + about 501 | about 536 ms |
| T0 embedding match | 34.7 + 18.9 + rule lookup (not measured) | about 54 ms + rule lookup |

## 6. What this means for the design

1. **T2 = Qwen3.5-9B, thinking off. gpt-oss-20b drops to a distant runner-up.**
   - Qwen: 27/1/2 final, all 10 Mac/music commands, every relative date right in tool arguments.
   - gpt-oss: 23/2/5, and it drops the second call on compound requests (#9, #10).
   - Qwen uses 7.30 GB after warm-up against 12.76 GB.
   - The cost is speed: 22.7 against 34.9 tok/s, and 1810.6 against 1337.3 ms to a tool call.
   - Two design-doc facts (section 8.2: "MLX", "42 tok/s") are wrong for gpt-oss: the model tested ran on llama.cpp, not MLX, and decoded at 34.9 tok/s, not 42.
2. **Guards Qwen needs (code, not prompt):**
   - Answer clock and time-zone questions from the system clock. #23 was 4 hours off.
   - Keep CONFIRM on any side-effecting call the user didn't name. #17 created an unasked-for reminder.
   - A chat-mode check against claimed actions. Both dinner replies said "I'm grabbing you some frozen dumplings and heating them up in the microwave", and run 2 offered to place an order.
3. **Apple FM's role in T1: single-intent, date-free commands only, prewarmed.**
   - It scored 10/10 on Mac/music, 2/2 coding and 2/2 memory.
   - It failed all 3 no-tool commands, got 3 named-day dates wrong, and dropped the date entirely once.
   - Send anything with a date, an email, or chat to T2.
   - Prewarm the session. On one prompt it cut the total from 1359.7 to 872.1 ms (time to tool call about 989 to 501 ms).
   - The design doc's "~0.8 s for a full tool turn" (section 8.2, T1 row) holds only when prewarmed. Without prewarm it measured 1891.5 ms total and 1258.7 ms to the tool call.
   - **Open:** Apple FM had the best persona score (3.2 against 2.4) and the fastest chat total (1032.2 ms). Is it worth trying for short chat replies, given that it invents tool results?
4. **Tool commands can't hit 1.0 s through an LLM on this Mac.**
   - Qwen's time is decode-bound: about 44.5 output tokens per call at about 22.7 tok/s.
   - Route T0 commands (volume, pause, timers, open app) through rules plus embeddings. The query embedding costs 18.93 ms.
   - Play the "On it." clip from that router, not after the LLM.
   - **Open:** shorter tool and argument names would cut the tokens per call. Not measured.
5. **Prewarm everything at login and keep it resident.**
   - First-launch compiles: Ultra 7863.3 ms, Kokoro 9454.9 ms, CTC 11353.3 ms, Phonon 2697.9 ms, EOU 1142.5 ms. Later launches take 14.8-165.5 ms.
   - Qwen: 2318.3 ms load and a 4550.6 ms first request. Use `keep_alive=-1`.
   - Keep the system-prompt prefix static. The current test prompt puts "Current local time" in its second sentence, so a live clock would invalidate the cached prefix on every request (about 1.76 s for 1.6k tokens). Put time, memory facts and other changing context at the end.
6. **Wake-word double-check must accept "Ryan".**
   - Ultra heard "Hey/Okay Ryan" in 2 of 3 Orion clips, and EOU streaming did the same.
   - A check that requires the literal text "Orion" would reject most real wake-ups.
   - Match "hey/okay Ryan" at the start of an utterance as the wake phrase, or retest boosting with an alias ("Ryan") and a higher weight (FluidAudio allows up to 6.0 per term, default 4.5; untested).
   - **Open:** recheck on the owner's real voice; this is synthetic audio.
7. **EOU streaming: inject trailing silence before `finish()` and add a short pre-roll.**
   - The WER goes from 0.223 to 0.126, at an estimated 20-23 ms final latency.
   - Keep EOU for live captions only. Ultra (WER 0.029) gives the final transcript.
8. **Trim Phonon's leading silent frames.** This saves about 128-178 ms of dead air and is the difference between 790 and about 940 ms in budget (a).
9. **Kokoro stays runner-up.** Warm, it is fine: 67.1 ms median, no stalls with a warm cache. With a fresh compile cache it stalled for 10.7-12.0 s, and it isn't streamed. Phonon is faster to first frame and had no stalls.
10. **Memory budget (24 GB machine)**, to be capped in code:

| Component | Size |
|---|---|
| Qwen | 7.30 GB after warm-up (7.135 GB bare load), plus usually about 0.105 GB (sometimes about 0.16 GB) per distinct prompt. 11.69 GB after about 36 prompts, no cap seen. |
| Embeddings | 0.97 GB with `num_ctx` 2048. Never the default: 4.62 GB. |
| Voice models | about 0.03-0.36 GB resident each per `task_info` (EOU 356 MB, Phonon 150 MB, Ultra+CTC 130 MB, VAD 32 MB). Neural Engine memory may be undercounted. |
| Apple FM | managed by the OS |

   - Total: roughly 8.9 GB at start, rising toward 13.3 GB or more if Qwen's cache isn't capped.
   - gpt-oss would start at 12.76 GB.
11. **Contention is acceptable.** Voice stays fast while Qwen decodes: Phonon's first frame at 9.5 ms, EOU final latency at 15.4 ms. Plan for Qwen to run about 18% slower while Orion speaks.

**Open questions:**
- Real-voice WER and Orion recognition.
- WebSocket and audio-output latency.
- Apple FM prewarm on all 30 commands.
- Where Qwen's cache growth stops, or which setting caps it.
- gpt-oss's true memory.
- Whether a clause-boundary first chunk beats 746 ms.
- Multi-step tool loops.
- A rerun on AC power.

## 7. Measurement caveats and anomalies

- **Battery power.** Every brain, Apple FM and voice file records "Battery Power" (100% at the start, 96% by the ASR recheck). `voice/README.md`, `brain/run_all.sh` and `voice/run_all.sh` asked for AC power, so this is a protocol deviation. Whether battery power slowed any number wasn't tested.
- **Background load.** Stats, a menu-bar system monitor, was among the top CPU processes: 7.1% before the Apple FM run (second to `top` itself at 7.7%), and the top process at 14.8% right after the Ultra stage, together with ANECompilerService at 3.6%. Free memory was 71-80% between runs.
- **Greedy decoding.** At temperature 0 (seed 1, or greedy on Apple FM), run 2 duplicated run 1 for every tool command, for every chat reply except Qwen's prompts 0 and 1, and for every transcript. The real independent sample is about half of n, and the p95 values rest on duplicated points.
- **Small samples.**
  - Contention decode during EOU: 2 requests.
  - Apple FM prewarm: 3 pairs, one prompt.
  - Cache-miss latencies: 1 sample each.
  - ASR: 103 reference words.
  - Persona: 5 prompts.
- **Tool-command "ttft" is the complete tool call (corrected).** For gpt-oss, ttft = time to tool call = total. Apple FM's total includes a final answer after the stub result, so compare models on time to tool call only.
- **Prefix-cache hits blur "cold".** After a fresh load, the first request can already be a cache hit, so cold-request numbers depend on what earlier runs left behind.
- **EOU numbers come from unpadded audio that cut off last words (corrected above).** The raw 7.006 ms and 0.223 WER don't describe a real push-to-talk turn.
- **Phonon's first-frame time is compute, not audible speech (corrected above).** The first frame is silent.
- **Ultra's RTFx overstates throughput on short commands.** Latency has a fixed floor of about 31-39 ms per utterance.
- **The first-chunk rule differs between harnesses** (Ollama requires whitespace after the punctuation; Apple FM doesn't).
- **Memory figures are estimates.** `ollama ps` sizes are allocation estimates. `task_info` may miss Neural Engine memory.
- **Extra runs.**
  - The audit made one extra Qwen load (`results/recheck-qwen-memory.json`). Qwen was unloaded afterwards.
  - It made one padded-audio EOU run (`results/recheck-asr-stream-padded.json`).
  - The Kokoro warm-cache rerun is `results/voice-kokoro-warmcache.json`.
  - No eval or raw result files were edited.
