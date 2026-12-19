# KV cache policy decision

- Date: 2026-12-19
- Ollama: 0.40.24, model `qwen3.5:9b-nvfp4`
- Prefix: about 674 tokens (rules, examples, synthetic eval profile card)
- Method: `evals/bench_cache_policy.py`; per policy a warm-up, then 5 fixed questions with the chat service's options (temperature 0.7, num_predict 400), each after a 35 s pause. Raw JSON is in the gitignored `evals/results/`.

| Policy | Median TTFT | Max TTFT | Cached tokens on turns 1-5 | Resident after turns |
|---|---|---|---|---|
| lean | 911.1 ms | 949.3 ms | 0, 0, 0, 0, 0 | about 7.13 GB, flat |
| balanced | 184.9 ms | 1366.2 ms | 0, 637, 637, 637, 0 | 7.44 to 7.65 GB (about 0.1 GB per turn), then back to 7.13 to 7.26 GB |

Difference in medians: about 726 ms, well over the 150 ms threshold. `lean` never reused the prefix after a pause. `balanced` reused it on most turns; the first turn paid for populating the cache, and in this run the cache was dropped once (resident fell back to the base size) and the next turn paid again. An earlier run of the same bench without the chat options gave the same picture (lean median 1023.8 ms, balanced 184.5 ms, balanced resident growing to 7.86 GB over 5 turns).

## Decision

**balanced.** The Task 15 reload above the resident threshold stays the memory guard, because resident size grows under `balanced`. Task 21 uses `OLLAMA_KV_CACHE_POLICY=balanced` (`OllamaEnv.cachePolicy = "balanced"`), and Task 18's eval passes `policy="balanced"` to `private_ollama`.
