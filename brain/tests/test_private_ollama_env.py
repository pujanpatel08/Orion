from private_ollama import ollama_env


def test_env_is_built_from_scratch():
    env = ollama_env("/Users/x", 50123, "/k", policy="balanced")
    assert env == {"HOME": "/Users/x", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "OLLAMA_HOST": "127.0.0.1:50123",
                   "OLLAMA_KV_CACHE_DIR": "/k", "OLLAMA_KV_CACHE_DISK_SIZE": "2GiB", "OLLAMA_KV_CACHE_DISK_TTL": "24h",
                   "OLLAMA_KV_CACHE_POLICY": "balanced", "OLLAMA_KV_CACHE_TYPE": "q8_0", "LLAMA_ARG_CACHE_RAM": "512", "OLLAMA_NOPRUNE": "1", "OLLAMA_NO_CLOUD": "1", "OLLAMA_KEEP_ALIVE": "-1",
                   "OLLAMA_CONTEXT_LENGTH": "32768", "OLLAMA_NUM_PARALLEL": "1", "OLLAMA_MAX_LOADED_MODELS": "2", "OLLAMA_MAX_QUEUE": "8"}
