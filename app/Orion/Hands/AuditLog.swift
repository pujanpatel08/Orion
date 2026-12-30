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
    private let write: (Int32, UnsafeRawPointer?, Int) -> Int
    private(set) var chainWarning: String?
    private(set) var count = 0
    private var lastHash = AuditLog.genesis

    init(dir: URL, head: any ChainHeadStore, now: @escaping () -> Date = Date.init,
         write: @escaping (Int32, UnsafeRawPointer?, Int) -> Int = { Darwin.write($0, $1, $2) }) throws {
        self.head = head
        self.now = now
        self.write = write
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
            try startNewSegment()
        }
    }

    /// The log no longer matches its head. Keep the old file under a new name and start a fresh
    /// log whose first line records the kept file's name, SHA-256 and line count, so the break is
    /// reported once and the kept file can still be checked later.
    private func startNewSegment() throws {
        let fm = FileManager.default
        var keptName = ""
        var keptDigest = ""
        var keptLines = 0
        if fm.fileExists(atPath: fileURL.path) {
            let stamp = ISO8601DateFormatter().string(from: now()).replacingOccurrences(of: ":", with: "")
            let dir = fileURL.deletingLastPathComponent()
            var name = "audit-broken-\(stamp).jsonl"
            var n = 1
            while fm.fileExists(atPath: dir.appending(path: name).path) { name = "audit-broken-\(stamp)-\(n).jsonl"; n += 1 }
            let dest = dir.appending(path: name)
            try fm.moveItem(at: fileURL, to: dest)
            keptName = name
            keptDigest = Self.fileDigest(dest) ?? ""
            keptLines = lines(of: dest).count
        }
        count = 0
        lastHash = Self.genesis
        try append(AuditEvent(callId: "", event: "chain_reset", tool: "",
                              args: .object(["file": .string(keptName), "sha256": .string(keptDigest), "lines": .number(Double(keptLines))]),
                              origin: "", tier: "", reason: "head or chain mismatch", outcome: ""))
    }

    private static func fileDigest(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func lines(of url: URL) -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    private static func hash(_ line: String) -> String {
        SHA256.hash(data: Data(line.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func lines() -> [String] { lines(of: fileURL) }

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
        let end = lseek(fd, 0, SEEK_END)
        let bytes = Array((line + "\n").utf8)
        var written = 0
        while written < bytes.count {
            let n = bytes[written...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            guard n > 0 else {
                // Take back a half-written line (a full disk), or the next one would be glued onto it.
                if written > 0, end >= 0 { ftruncate(fd, end) }
                throw CocoaError(.fileWriteUnknown)
            }
            written += n
        }
        lastHash = Self.hash(line)
        count += 1
        head.set(lastHash)
    }

    /// Re-hashes the whole file. A `chain_reset` line is allowed only as the first line. It names
    /// the broken file it replaced; when that file is still there its SHA-256 must match.
    func verify() -> Bool {
        let all = lines()
        guard let last = all.last else { return head.get() == nil }
        var prevHash = Self.genesis
        for (i, line) in all.enumerated() {
            let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            guard (obj?["prev"] as? String) == prevHash else { return false }
            if (obj?["event"] as? String) == "chain_reset" {
                guard i == 0 else { return false }
                let args = obj?["args"] as? [String: Any]
                if let name = args?["file"] as? String, !name.isEmpty {
                    // A name from the log is never a path: keep it inside the log's own folder.
                    guard name == (name as NSString).lastPathComponent, name.hasPrefix("audit-broken-") else { return false }
                    let kept = fileURL.deletingLastPathComponent().appending(path: name)
                    if FileManager.default.fileExists(atPath: kept.path), Self.fileDigest(kept) != (args?["sha256"] as? String) { return false }
                }
            }
            prevHash = Self.hash(line)
        }
        return head.get() == Self.hash(last)
    }
}
