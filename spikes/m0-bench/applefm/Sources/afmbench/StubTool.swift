import FoundationModels
import Synchronization

/// Records every stub tool call for one command: name, arguments and ms since the request started.
nonisolated final class CallRecorder: Sendable {
    struct Call: Sendable {
        let name: String
        let arguments: JSON
        let atMs: Double
    }

    private struct State {
        var start: ContinuousClock.Instant?
        var calls: [Call] = []
    }

    private let state = Mutex(State())

    func markStart() {
        state.withLock { $0.start = .now }
    }

    /// Returns how many calls have been recorded so far, including this one.
    func record(name: String, arguments: JSON) -> Int {
        let now = ContinuousClock.now
        return state.withLock { s in
            let at = s.start.map { msBetween($0, now) } ?? .nan
            s.calls.append(Call(name: name, arguments: arguments, atMs: at))
            return s.calls.count
        }
    }

    var calls: [Call] { state.withLock { $0.calls } }
}

nonisolated struct ToolCallLimitExceeded: Error, CustomStringConvertible {
    let limit: Int
    var description: String { "stub tool called more than \(limit) times in one command (loop guard)" }
}

/// A tool built at runtime from tools.json. It does nothing except record the call and return
/// a short stub so the model can finish its turn.
nonisolated struct StubTool: Tool {
    typealias Arguments = GeneratedContent
    typealias Output = String

    static let stubOutput = "Done."

    let spec: ToolSpec
    let recorder: CallRecorder
    let maxCalls: Int

    var name: String { spec.name }
    var description: String { spec.description }
    var parameters: GenerationSchema { spec.parameters }

    @concurrent func call(arguments: GeneratedContent) async throws -> String {
        let count = recorder.record(name: spec.name, arguments: JSON(arguments))
        if count > maxCalls { throw ToolCallLimitExceeded(limit: maxCalls) }
        return Self.stubOutput
    }
}

nonisolated extension JSON {
    init(_ content: GeneratedContent) {
        switch content.kind {
        case .null: self = .null
        case .bool(let b): self = .bool(b)
        case .number(let d): self = .number(d)
        case .string(let s): self = .string(s)
        case .array(let items): self = .array(items.map(JSON.init))
        case .structure(let properties, let orderedKeys):
            self = .object(orderedKeys.compactMap { key in properties[key].map { (key, JSON($0)) } })
        @unknown default:
            self = .string(content.jsonString)
        }
    }
}
