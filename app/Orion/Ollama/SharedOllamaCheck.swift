import Foundation

nonisolated enum SharedOllamaCheck {
    static func warning(psJSON: Data, model: String) -> String? {
        guard let bytes = OllamaProbe.residentBytes(model, psJSON: psJSON) else { return nil }
        let gb = String(format: "%.1f", Double(bytes) / 1e9)
        return "Ollama.app also has Qwen loaded (\(gb) GB). Quit Ollama.app to free that memory."
    }

    /// 2 s read-only GET of /api/ps on Ollama.app's own server. Nil if unreachable or nothing to warn about.
    static func run() async -> String? {
        guard let data = await OllamaHTTP.get(URL(string: "http://127.0.0.1:\(OllamaEnv.sharedPort)/api/ps")!, timeout: 2) else { return nil }
        return warning(psJSON: data, model: OllamaEnv.model)
    }
}

nonisolated enum OllamaHTTP {
    static func get(_ url: URL, timeout: TimeInterval) async -> Data? {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = timeout
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: url); req.timeoutInterval = timeout
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
