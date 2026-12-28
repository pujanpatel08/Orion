import Foundation

enum AppStatus {
    /// The model is out of memory because nobody is using Orion. It loads again when Orion is opened.
    static let resting = "Qwen resting (memory freed)"

    static func line(status: StatusResult?, brain: BrainSupervisor.State, ollama: OllamaSupervisor.State) -> String {
        switch brain {
        case .missingVenv: return "Brain not installed. Run scripts/install.sh."
        case .gaveUp: return "Brain keeps crashing. See brain.log in the Orion logs folder."
        default: break
        }
        if case .failed(let msg) = ollama { return msg }
        if let status {
            switch status.ollama {
            case "ready": return "Qwen ready (\(String(format: "%.1f", status.residentGb)) GB)"
            case "loading": return "Loading Qwen…"
            case "asleep": return resting
            case "down": return "Model offline"
            default: break
            }
        }
        return "Starting…"
    }
}
