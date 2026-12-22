import Foundation

nonisolated enum OllamaEnv {
    static let binary = "/Applications/Ollama.app/Contents/Resources/ollama"
    static let model = "orion-abliterated:9b"
    static let testedVersion = "0.40.24"
    static let sharedPort: UInt16 = 11434
    /// Recorded in brain/evals/CACHE_POLICY.md (Task 17).
    static let cachePolicy = "balanced"

    static func make(home: String, port: UInt16, kvCacheDir: String) -> [String: String] {
        [
            "HOME": home,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "OLLAMA_HOST": "127.0.0.1:\(port)",
            "OLLAMA_KV_CACHE_DIR": kvCacheDir,
            "OLLAMA_KV_CACHE_DISK_SIZE": "2GiB",
            "OLLAMA_KV_CACHE_DISK_TTL": "24h",
            "OLLAMA_KV_CACHE_POLICY": cachePolicy,
            "OLLAMA_NOPRUNE": "1",
            "OLLAMA_NO_CLOUD": "1",
            "OLLAMA_KEEP_ALIVE": "-1",
            "OLLAMA_CONTEXT_LENGTH": "32768",
            "OLLAMA_NUM_PARALLEL": "1",
            "OLLAMA_MAX_LOADED_MODELS": "2",
            "OLLAMA_MAX_QUEUE": "8",
        ]
    }
}
