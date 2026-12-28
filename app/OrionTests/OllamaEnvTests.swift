import Testing
@testable import Orion

@Suite struct OllamaEnvTests {
    @Test func envIsExact() {
        #expect(OllamaEnv.make(home: "/Users/x", port: 50123, kvCacheDir: "/k") == [
            "HOME": "/Users/x", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "OLLAMA_HOST": "127.0.0.1:50123",
            "OLLAMA_KV_CACHE_DIR": "/k", "OLLAMA_KV_CACHE_DISK_SIZE": "2GiB", "OLLAMA_KV_CACHE_DISK_TTL": "24h",
            "OLLAMA_KV_CACHE_POLICY": OllamaEnv.cachePolicy, "OLLAMA_KV_CACHE_TYPE": "q8_0", "LLAMA_ARG_CACHE_RAM": "512", "OLLAMA_NOPRUNE": "1", "OLLAMA_NO_CLOUD": "1",
            "OLLAMA_KEEP_ALIVE": "-1", "OLLAMA_CONTEXT_LENGTH": "32768", "OLLAMA_NUM_PARALLEL": "1",
            "OLLAMA_MAX_LOADED_MODELS": "2", "OLLAMA_MAX_QUEUE": "8"])
    }
    @Test func policyMatchesTheRecordedDecision() { #expect(["lean", "balanced"].contains(OllamaEnv.cachePolicy)) }
}
