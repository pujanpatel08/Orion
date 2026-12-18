# M0 benchmark spike (throwaway)

Throwaway code for milestone M0 in the [design doc](../../docs/superpowers/specs/2026-12-18-orion-design.md): measure the candidate models on this Mac before Orion commits to them. Nothing here is product code; M1 starts fresh.

- `eval/`: the test set. 14 tools, 30 commands with expected tool calls (graded against a fixed "now" of Wed 2026-12-16 14:30 America/New_York), and 5 chat prompts for time to first word and persona.
- `brain/`: Python harness for the Ollama models (Qwen3.5-9B, gpt-oss-20b) and the embedding model.
- `applefm/`: Swift harness for Apple's on-device Foundation Models.
- `voice/`: Swift harness for FluidAudio speech-to-text, VAD and the two voices. Test audio is generated with macOS `say` and never committed.
- `results/`: raw numbers (JSON) from the runs. `RESULTS.md` summarizes them.

Benchmarks run one at a time so they don't skew each other's timings. No personal data goes in here.
