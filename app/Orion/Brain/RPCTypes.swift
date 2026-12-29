import Foundation

nonisolated enum RPCCoding {
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()
}

nonisolated struct EmptyParams: Codable, Equatable {}
nonisolated struct ChatSendParams: Codable, Equatable {
    let text: String
    let sessionId: String?
    let origin: ChatStore.TurnOrigin
    init(text: String, sessionId: String? = nil, origin: ChatStore.TurnOrigin = .typed) {
        self.text = text; self.sessionId = sessionId; self.origin = origin
    }
    enum CodingKeys: String, CodingKey { case text, sessionId, origin }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId)
        origin = try c.decodeIfPresent(ChatStore.TurnOrigin.self, forKey: .origin) ?? .typed
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(text, forKey: .text)
        try c.encode(origin, forKey: .origin)
        try c.encodeIfPresent(sessionId, forKey: .sessionId)
    }
}
nonisolated struct ChatSendResult: Codable, Equatable { let requestId: String }
nonisolated struct ChatCancelParams: Codable, Equatable { let requestId: String }
nonisolated struct SessionsListParams: Codable, Equatable { let limit: Int }
nonisolated struct ConversationSummary: Codable, Equatable, Identifiable {
    let id, startedAt, lastActivityAt, title: String
}
nonisolated struct SessionsListResult: Codable, Equatable { let sessions: [ConversationSummary] }
nonisolated struct SessionGetParams: Codable, Equatable { let id: String }
nonisolated struct StoredMessage: Codable, Equatable { let role, content, createdAt: String }
nonisolated struct SessionGetResult: Codable, Equatable { let id: String; let messages: [StoredMessage] }
nonisolated struct SessionNewResult: Codable, Equatable { let id: String }
nonisolated struct OkResult: Codable, Equatable { let ok: Bool }
nonisolated struct StatusResult: Codable, Equatable {
    let ollama: String
    let residentGb: Double
    let brainVersion: String
}

nonisolated enum ImportKind: String, Codable, Equatable {
    case claudeExport = "claude_export", aboutMe = "about_me", dump
}
nonisolated struct ImportStartParams: Codable, Equatable { let path: String; let kind: ImportKind }
nonisolated struct ImportStartResult: Codable, Equatable { let jobId: String }

nonisolated struct Fact: Codable, Equatable, Identifiable {
    let id, category, text, evidence: String
    let confidence: Double
    let sensitive: Bool
    let warning: String?
    let defaultKeep: Bool
    let origin: String
    let source: String?
    let validFrom: String?
}
nonisolated struct PendingList: Codable, Equatable { let facts: [Fact] }

nonisolated struct Decision: Codable, Equatable {
    enum Action: String, Codable, Equatable { case keep, edit, drop }
    let id: String
    let action: Action
    let text: String?
}
nonisolated struct ResolveParams: Codable, Equatable { let decisions: [Decision] }
nonisolated struct ResolveResult: Codable, Equatable { let kept, dropped: Int }

nonisolated enum BrainNotification: Equatable {
    /// `cloudOK`: the brain cleared this text for an online voice. Missing means no.
    case chatDelta(requestId: String, text: String, cloudOK: Bool = false)
    case chatDone(requestId: String, droppedSentences: Int)
    case chatError(requestId: String, message: String)
    case importProgress(jobId: String, done: Int, total: Int)
    case importDone(jobId: String, pending: Int)
    case importError(jobId: String, message: String)
    case statusChanged(ollama: String, residentGb: Double)
    case actionRun(ActionRequest)
    case actionCancel(callId: String)
    case unknown(String)

    private struct Delta: Decodable { let requestId, text: String; let cloudOk: Bool? }
    private struct Done: Decodable { let requestId: String; let droppedSentences: Int }
    private struct Err: Decodable { let requestId, message: String }
    private struct Progress: Decodable { let jobId: String; let done, total: Int }
    private struct ImpDone: Decodable { let jobId: String; let pending: Int }
    private struct ImpErr: Decodable { let jobId, message: String }
    private struct CancelBody: Decodable {
        let callId: String
        enum CodingKeys: String, CodingKey { case callId = "call_id" }
    }
    private struct Status: Decodable { let ollama: String; let residentGb: Double }

    static func decode(method: String, params: Data) throws -> BrainNotification {
        let d = RPCCoding.decoder
        switch method {
        case "chat.delta":
            let p = try d.decode(Delta.self, from: params); return .chatDelta(requestId: p.requestId, text: p.text, cloudOK: p.cloudOk ?? false)
        case "chat.done":
            let p = try d.decode(Done.self, from: params); return .chatDone(requestId: p.requestId, droppedSentences: p.droppedSentences)
        case "chat.error":
            let p = try d.decode(Err.self, from: params); return .chatError(requestId: p.requestId, message: p.message)
        case "import.progress":
            let p = try d.decode(Progress.self, from: params); return .importProgress(jobId: p.jobId, done: p.done, total: p.total)
        case "import.done":
            let p = try d.decode(ImpDone.self, from: params); return .importDone(jobId: p.jobId, pending: p.pending)
        case "import.error":
            let p = try d.decode(ImpErr.self, from: params); return .importError(jobId: p.jobId, message: p.message)
        case "status.changed":
            let p = try d.decode(Status.self, from: params); return .statusChanged(ollama: p.ollama, residentGb: p.residentGb)
        case "action.run":
            // Plain decoder: the RPC one would rewrite the keys inside `args`.
            return .actionRun(try JSONDecoder().decode(ActionRequest.self, from: params))
        case "action.cancel":
            return .actionCancel(callId: try JSONDecoder().decode(CancelBody.self, from: params).callId)
        default:
            return .unknown(method)
        }
    }
}
