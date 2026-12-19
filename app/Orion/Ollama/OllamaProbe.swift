import Foundation

nonisolated enum OllamaProbe {
    static func isHealthy(body: Data) -> Bool {
        String(decoding: body, as: UTF8.self).contains("Ollama is running")
    }

    static func version(from data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["version"] as? String
    }

    static func hasModel(_ model: String, tagsJSON: Data) -> Bool {
        models(in: tagsJSON).contains { ($0["name"] as? String) == model || ($0["model"] as? String) == model }
    }

    static func residentBytes(_ model: String, psJSON: Data) -> Int64? {
        let m = models(in: psJSON).first { ($0["name"] as? String) == model || ($0["model"] as? String) == model }
        return (m?["size"] as? NSNumber)?.int64Value
    }

    private static func models(in data: Data) -> [[String: Any]] {
        ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["models"] as? [[String: Any]]) ?? []
    }
}
