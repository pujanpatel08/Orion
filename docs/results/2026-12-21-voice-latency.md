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

Verdict against 1.0 s (end of speech to first audio): push-to-talk PASS (median 589 ms; 1 of 5 runs, 1041 ms, was over). Wake goal met on median (980 ms) but only just: runs 1 and 2 were over 1.0 s, and the review re-check below measured a warm median of about 1.3 s, so treat the wake goal as missed. Wake transcript time (about 0.6 s) includes the VAD's 0.5 s silence hold before the segment is cut; the first-audio gap after the transcript is about 0.4 s for both kinds (brain, Qwen first sentence, Phonon). No tuning done in this task.

### Review re-check (same day, same machine, battery, Debug build of `1ef9dac`)

Push-to-talk reproduced: 806 (first after wake runs), 501, 475 ms first audio; transcript 274, 89, 79 ms.

Wake did not reproduce the numbers above. Seven runs: 1703 (cold, first after launch), 1431, 1301, 1224, 1306, 1305, 1296 ms first audio; transcript 640 to 784 ms. Warm median about 1300 ms, so the wake goal (1.0 s) is **not** reliably met. Two more runs with `show` sent first gave 1282 and 1195 ms (the popup did not stay open, so this does not settle the cause).

Where the extra time goes: the wake transcript is about 0.1 s slower than above, and the gap from transcript to first audio is about 0.55 to 0.65 s for wake against about 0.4 s for push-to-talk on the same phrase. One difference on that path: a wake turn opens the popup (`showForWake`) between the transcript and `chat.submit`, while push-to-talk does not. That is a guess to check during tuning, not a finding. No tuning done here.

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

Difference about 0.9% of one core, under the 3% target (re-check: wake on, idle, 8 samples, mean 0.79, max 1.4). This uses the fake mic, so real AVAudioEngine tap cost is not included; the installed-build number is taken in Task 9.

## Sleep assertions

With wake on, `pmset -g assertions | grep -i -E "coreaudiod|Orion"` showed no coreaudiod or Orion idle-sleep assertion. This too ran on the fake mic (no real engine), so recheck on the installed build in Task 9.
