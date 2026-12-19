# KV cache policy decision

- Date: 2026-12-19
- Ollama: 0.40.24, model `qwen3.5:9b-nvfp4`
- Prefix: about 674 tokens (rules, examples, synthetic eval profile card)
- Method: `evals/bench_cache_policy.py`; per policy a warm-up, then 5 fixed questions, each after a 35 s pause. Raw JSON is in the gitignored `evals/results/`.

| Policy | Median TTFT | Max TTFT | Cached tokens on turns 2-5 | Resident after turns |
|---|---|---|---|---|
| lean | 1023.8 ms | 1393.9 ms | 0 | about 7.13 GB, flat |
| balanced | 184.5 ms | 1333.8 ms | 637 | 7.44 to 7.86 GB, growing about 0.1 GB per turn |

Difference in medians: about 839 ms, well over the 150 ms threshold. `lean` never reused the prefix after the pause; `balanced` did on every turn after the first (the first balanced turn paid for populating the cache).

## Decision

**balanced.** The Task 15 reload above the resident threshold stays the memory guard, because resident size grows under `balanced`. Task 21 uses `OLLAMA_KV_CACHE_POLICY=balanced`.
