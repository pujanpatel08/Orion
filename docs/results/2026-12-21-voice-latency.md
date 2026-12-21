# Voice latency and wake listening CPU (2026-12-21)

Machine: Apple M5. Power: battery (89%, discharging). Debug build of commit `047a202`.
Method: fake mic (`ORION_FAKE_MIC_WAV`, `FileMic`) fed with `say` WAVs at 16 kHz; driven with the probe. The fake mic skips the room and the mic hardware, so these numbers are the compute path: VAD, Parakeet, brain, Qwen, Phonon and audio output. Far-field pickup is covered by the owner's check. Phrases: "Hey Orion, what time is it in Tokyo", "Hey Orion", "what time is it in Tokyo", "I think we should get lunch at noon and then go for a walk", "Ryanair has cheap flights to Lisbon".

## Latency (ms, end of speech to transcript / to first spoken audio)

Push-to-talk (5 runs after a warm-up pass):

| Run | transcriptMs | firstAudioMs |
|---|---|---|
| 1 | 189 | 589 |
| 2 | 191 | 692 |
| 3 | 85 | 481 |
| 4 | 149 | 1041 |
| 5 | 75 | 462 |
| median | 149 | 589 |

Wake ("Hey Orion, what time is it in Tokyo", segment cut by VAD):

| Run | transcriptMs | firstAudioMs |
|---|---|---|
| 1 | 615 | 1127 |
| 2 | 605 | 1034 |
| 3 | 584 | 967 |
| 4 | 585 | 980 |
| 5 | 585 | 969 |
| median | 585 | 980 |

Verdict against 1.0 s (end of speech to first audio): push-to-talk PASS (median 589 ms; 1 of 5 runs, 1041 ms, was over). Wake goal met on median (980 ms) but only just: runs 1 and 2 were over 1.0 s. Wake transcript time (about 0.6 s) includes the VAD's 0.5 s silence hold before the segment is cut; the first-audio gap after the transcript is about 0.4 s for both kinds (brain, Qwen first sentence, Phonon). No tuning done in this task.

## Behaviour checks

- `bare` then 2 s: voiceState `wakeListening`. PASS
- Then `q` ("what time is it in Tokyo"): a Tokyo turn and reply. PASS
- `bare`, then nothing for 8+ s: voiceState `idle`, voiceNote empty. PASS
- `chatter` and `ryanair`: `wakeDiscarded` +2, `wakeCount` and `turns` unchanged. PASS
- `voice begin` with wake on: `micStreaming` false; `voice end`: true again. PASS

## CPU (Debug build, fake mic, 12 samples 5 s apart)

| Setting | mean %CPU | max %CPU |
|---|---|---|
| wake on, idle | 0.94 | 1.7 |
| wake off | 0.00 | 0.0 |

Difference about 0.9% of one core, under the 3% target. This uses the fake mic, so real AVAudioEngine tap cost is not included; the installed-build number is taken in Task 9.

## Sleep assertions

With wake on, `pmset -g assertions | grep -i -E "coreaudiod|Orion"` showed no coreaudiod or Orion idle-sleep assertion. This too ran on the fake mic (no real engine), so recheck on the installed build in Task 9.
