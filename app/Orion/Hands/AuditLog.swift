import Foundation
import CryptoKit
import Darwin

nonisolated struct AuditEvent: Sendable {
    var callId: String
    var event: String
    var tool: String
    var args: JSONValue
    var origin: String
    var tier: String
    var reason: String
    var outcome: String
}

/// An append-only JSON-lines log. Each line carries `prev`, the SHA-256 of the line before it, and
/// the newest line's hash is also kept in `head` (the keychain), so edits, deletions and
/// truncation show up in `verify()`.
final class AuditLog {
    static let genesis = String(repeating: "0", count: 64)
    static let warning = "Audit log changed outside Orion."

    let fileURL: URL
    private let head: any ChainHeadStore
    private let now: () -> Date
    private(set) var chainWarning: String?
    private(set) var count = 0
    private var lastHash = AuditLog.genesis

    init(dir: URL, head: any ChainHeadStore, now: @escaping () -> Date = Date.init) throws {
        self.head = head
        self.now = now
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        fileURL = dir.appending(path: "audit.jsonl")
        reload()
        if !verify() {
            chainWarning = Self.warning
            try append(AuditEvent(callId: "", event: "chain_reset", tool: "", args: .null, origin: "", tier: "",
                                  reason: "head or chain mismatch", outcome: ""))
        }
    }

    private static func hash(_ line: String) -> String {
        SHA256.hash(data: Data(line.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func lines() -> [String] {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    private func reload() {
        let all = lines()
        count = all.count
        lastHash = all.last.map(Self.hash) ?? Self.genesis
    }

    func append(_ e: AuditEvent) throws {
        let ts = ISO8601DateFormatter().string(from: now())
        let record: [String: JSONValue] = [
            "ts": .string(ts), "seq": .number(Double(count)), "callId": .string(e.callId), "event": .string(e.event),
            "tool": .string(e.tool), "args": e.args, "origin": .string(e.origin), "tier": .string(e.tier),
            "reason": .string(e.reason), "outcome": .string(e.outcome), "prev": .string(lastHash),
        ]
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let line = String(decoding: try enc.encode(JSONValue.object(record)), as: UTF8.self)
        let fd = open(fileURL.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(fd) }
        fchmod(fd, 0o600)
        let bytes = Array((line + "\n").utf8)
        var written = 0
        while written < bytes.count {
            let n = bytes[written...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            guard n > 0 else { throw CocoaError(.fileWriteUnknown) }
            written += n
        }
        lastHash = Self.hash(line)
        count += 1
        head.set(lastHash)
    }

    /// Re-hashes the whole file. A `chain_reset` line starts a new segment, so one flagged break
    /// does not fail every later check.
    func verify() -> Bool {
        let all = lines()
        guard let last = all.last else { return head.get() == nil }
        var prevHash: String?
        for line in all {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let prev = obj["prev"] as? String else { return false }
            if (obj["event"] as? String) != "chain_reset", let p = prevHash, prev != p { return false }
            if prevHash == nil && prev != Self.genesis && (obj["event"] as? String) != "chain_reset" { return false }
            prevHash = Self.hash(line)
        }
        return head.get() == Self.hash(last)
    }
}
