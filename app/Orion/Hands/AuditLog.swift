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
        // A write cut short (a crash mid-line) must not glue the next line onto it.
        if let fh = try? FileHandle(forReadingFrom: fileURL), let end = try? fh.seekToEnd(), end > 0 {
            try? fh.seek(toOffset: end - 1)
            let lastByte = try? fh.read(upToCount: 1)
            try? fh.close()
            if lastByte != Data("\n".utf8), let w = try? FileHandle(forWritingTo: fileURL) {
                _ = try? w.seekToEnd(); try? w.write(contentsOf: Data("\n".utf8)); try? w.close()
            }
        }
        reload()
        if !verify() {
            chainWarning = Self.warning
            // The reset line seals what is in the file now, so the break is reported once and any
            // later edit before this line still shows up.
            try append(AuditEvent(callId: "", event: "chain_reset", tool: "", args: .object(["prefix": .string(Self.digest(lines()))]),
                                  origin: "", tier: "", reason: "head or chain mismatch", outcome: ""))
        }
    }

    /// SHA-256 of the given lines as they sit in the file, one per line.
    private static func digest<S: Sequence>(_ lines: S) -> String where S.Element == String {
        var h = SHA256()
        for line in lines { h.update(data: Data((line + "\n").utf8)) }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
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

    /// Re-hashes the whole file. A `chain_reset` line starts a new segment: it carries the digest of
    /// every line before it, so a break it already reported does not fail every later check, while
    /// an edit made before it after the fact still does.
    func verify() -> Bool {
        let all = lines()
        guard let last = all.last else { return head.get() == nil }
        var prevHash = Self.genesis
        var broken = false
        var running = SHA256()
        for line in all {
            let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            let prev = obj?["prev"] as? String
            if (obj?["event"] as? String) == "chain_reset" {
                let sealed = running.finalize().map { String(format: "%02x", $0) }.joined()
                if let prefix = (obj?["args"] as? [String: Any])?["prefix"] as? String, prefix == sealed { broken = false }
                else if prev != prevHash { broken = true }
            } else if prev != prevHash {
                broken = true
            }
            prevHash = Self.hash(line)
            running.update(data: Data((line + "\n").utf8))
        }
        return !broken && head.get() == Self.hash(last)
    }
}
