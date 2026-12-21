import Foundation

/// How much say the owner gets before an action runs. The wire form is a lowercase string.
nonisolated enum ActionTier: Int, Codable, Comparable, Sendable {
    case auto, confirm, never

    static func < (a: ActionTier, b: ActionTier) -> Bool { a.rawValue < b.rawValue }

    private var word: String { ["auto", "confirm", "never"][rawValue] }

    init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        switch s {
        case "auto": self = .auto
        case "confirm": self = .confirm
        case "never": self = .never
        default:
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown tier \(s)"))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(word)
    }
}

/// A small JSON tree. Numbers are doubles. Wire keys keep the sender's spelling: decode and
/// encode these with plain coders, because the RPC coders rewrite dictionary keys.
nonisolated enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    var string: String? { if case .string(let s) = self { return s }; return nil }

    /// Mirrors the brain's `_nonempty`: true when anything inside is truthy.
    var hasContent: Bool {
        switch self {
        case .null: false
        case .bool(let b): b
        case .number(let n): n != 0
        case .string(let s): !s.isEmpty
        case .array(let a): a.contains { $0.hasContent }
        case .object(let o): o.values.contains { $0.hasContent }
        }
    }
}

nonisolated struct ActionRequest: Codable, Equatable, Sendable {
    let callId, requestId, tool: String
    let args: JSONValue
    let tier: ActionTier
    let reason: String
    let summary: String
    let tainted: Bool

    enum CodingKeys: String, CodingKey {
        case callId = "call_id", requestId = "request_id", tool, args, tier, reason, summary, tainted
    }
}

nonisolated struct ActionResultParams: Codable, Equatable, Sendable {
    let callId: String
    let ok: Bool
    let result: JSONValue?
    let error: String?
    let undoId: String?

    init(callId: String, ok: Bool, result: JSONValue? = nil, error: String? = nil, undoId: String? = nil) {
        self.callId = callId; self.ok = ok; self.result = result; self.error = error; self.undoId = undoId
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(callId, forKey: .callId)
        try c.encode(ok, forKey: .ok)
        try c.encodeIfPresent(result, forKey: .result)
        try c.encodeIfPresent(error, forKey: .error)
        try c.encodeIfPresent(undoId, forKey: .undoId)
    }
}

nonisolated struct ActionCancelParams: Codable, Equatable, Sendable { let callId: String }
