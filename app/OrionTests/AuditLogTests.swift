import Testing
import Foundation
import Darwin
import CryptoKit
@testable import Orion

@Suite struct AuditLogTests {
    static func tmp() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "orion-audit-\(UUID().uuidString)", directoryHint: .isDirectory)
    }
    static func event(_ n: Int) -> AuditEvent {
        AuditEvent(callId: "c\(n)", event: "ran", tool: "open_app", args: .object(["name": .string("Notes")]),
                   origin: "typed", tier: "auto", reason: "named", outcome: "ok")
    }

    @Test func chainVerifies() throws {
        let log = try AuditLog(dir: Self.tmp(), head: MemoryChainHead())
        for n in 0..<5 { try log.append(Self.event(n)) }
        #expect(log.verify())
        #expect(log.count == 5)
    }

    @Test func editingALineBreaksVerify() throws {
        let log = try AuditLog(dir: Self.tmp(), head: MemoryChainHead())
        for n in 0..<4 { try log.append(Self.event(n)) }
        var text = try String(contentsOf: log.fileURL, encoding: .utf8)
        text = text.replacingOccurrences(of: "Notes", with: "Mail", options: [], range: text.range(of: "Notes"))
        try text.write(to: log.fileURL, atomically: false, encoding: .utf8)
        #expect(!log.verify())
    }

    @Test func deletingTheLastLineBreaksVerify() throws {
        let log = try AuditLog(dir: Self.tmp(), head: MemoryChainHead())
        for n in 0..<3 { try log.append(Self.event(n)) }
        var lines = try String(contentsOf: log.fileURL, encoding: .utf8).split(separator: "\n").map(String.init)
        lines.removeLast()
        try (lines.joined(separator: "\n") + "\n").write(to: log.fileURL, atomically: false, encoding: .utf8)
        #expect(!log.verify())
    }

    @Test func fileIsAppendOnlyAnd0600() throws {
        let dir = Self.tmp()
        let log = try AuditLog(dir: dir, head: MemoryChainHead())
        try log.append(Self.event(0))
        let first = try Data(contentsOf: log.fileURL)
        try log.append(Self.event(1))
        let second = try Data(contentsOf: log.fileURL)
        #expect(second.starts(with: first))
        func mode(_ u: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions]) as? Int) ?? -1 }
        #expect(mode(log.fileURL) == 0o600)
        #expect(mode(dir) == 0o700)
    }

    @Test func lineCarriesTheFields() throws {
        let log = try AuditLog(dir: Self.tmp(), head: MemoryChainHead())
        try log.append(Self.event(7))
        let line = try String(contentsOf: log.fileURL, encoding: .utf8).split(separator: "\n")[0]
        let o = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        for k in ["ts", "seq", "callId", "event", "tool", "args", "origin", "tier", "reason", "outcome", "prev"] {
            #expect(o[k] != nil, "missing \(k)")
        }
        #expect(o["seq"] as? Int == 0)
    }

    static func broken(in dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("audit-broken-") && $0.pathExtension == "jsonl" }
    }
    static func sha(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    @Test func headMismatchStartsNewSegment() throws {
        let dir = Self.tmp()
        let head = MemoryChainHead()
        let log = try AuditLog(dir: dir, head: head)
        for n in 0..<3 { try log.append(Self.event(n)) }
        let before = try Data(contentsOf: log.fileURL)
        head.set("deadbeef")
        let reopened = try AuditLog(dir: dir, head: head)
        #expect(reopened.chainWarning == "Audit log changed outside Orion.")
        // The broken file is kept, and the new log opens with a reset that names it and its digest.
        let kept = Self.broken(in: dir)
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: kept[0]) == before)
        let lines = try String(contentsOf: reopened.fileURL, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines.count == 1 && lines[0].contains(#""event":"chain_reset""#))
        let o = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        let args = try #require(o["args"] as? [String: Any])
        #expect(args["file"] as? String == kept[0].lastPathComponent)
        #expect(args["sha256"] as? String == Self.sha(before))
        #expect(args["lines"] as? Int == 3)
        #expect(reopened.verify())
        try reopened.append(Self.event(9))
        #expect(reopened.verify())
    }

    @Test func cleanReopenHasNoWarning() throws {
        let dir = Self.tmp()
        let head = MemoryChainHead()
        let log = try AuditLog(dir: dir, head: head)
        try log.append(Self.event(0))
        let again = try AuditLog(dir: dir, head: head)
        #expect(again.chainWarning == nil)
        try again.append(Self.event(1))
        #expect(again.verify())
    }
    @Test func editedLineWarnsOnceThenTheKeptFileStaysChecked() throws {
        let dir = Self.tmp()
        let head = MemoryChainHead()
        let log = try AuditLog(dir: dir, head: head)
        for n in 0..<3 { try log.append(Self.event(n)) }
        var text = try String(contentsOf: log.fileURL, encoding: .utf8)
        text = text.replacingOccurrences(of: "Notes", with: "Mail", options: [], range: text.range(of: "Notes"))
        try text.write(to: log.fileURL, atomically: false, encoding: .utf8)
        let first = try AuditLog(dir: dir, head: head)
        #expect(first.chainWarning == AuditLog.warning)
        #expect(first.verify())
        let second = try AuditLog(dir: dir, head: head)
        #expect(second.chainWarning == nil)
        #expect(second.count == first.count)
        // Editing the kept file afterwards shows.
        let kept = try #require(Self.broken(in: dir).first)
        var again = try String(contentsOf: kept, encoding: .utf8)
        again = again.replacingOccurrences(of: "Mail", with: "Maps", options: [], range: again.range(of: "Mail"))
        try again.write(to: kept, atomically: false, encoding: .utf8)
        #expect(!second.verify())
    }

    @Test func resetAnywhereButTheFirstLineFailsVerify() throws {
        let dir = Self.tmp()
        let log = try AuditLog(dir: dir, head: MemoryChainHead())
        try log.append(Self.event(0))
        try log.append(AuditEvent(callId: "", event: "chain_reset", tool: "", args: .object(["file": .string(""), "sha256": .string(""), "lines": .number(0)]),
                                  origin: "", tier: "", reason: "forged", outcome: ""))
        try log.append(Self.event(2))
        #expect(!log.verify())
    }

    @Test func editingAnEarlierLineAfterAResetFailsVerify() throws {
        let dir = Self.tmp()
        let head = MemoryChainHead()
        let first = try AuditLog(dir: dir, head: head)
        try first.append(Self.event(0))
        head.set("deadbeef")
        let log = try AuditLog(dir: dir, head: head)
        for n in 1..<4 { try log.append(Self.event(n)) }
        #expect(log.verify())
        var text = try String(contentsOf: log.fileURL, encoding: .utf8)
        text = text.replacingOccurrences(of: "Notes", with: "Mail", options: [], range: text.range(of: "Notes"))
        try text.write(to: log.fileURL, atomically: false, encoding: .utf8)
        #expect(!log.verify())
    }

    @Test func halfWrittenLineIsTakenBack() throws {
        let dir = Self.tmp()
        let head = MemoryChainHead()
        var full = false
        var calls = 0
        // A disk that fills up in the middle of a line: ten bytes go in, then nothing.
        let log = try AuditLog(dir: dir, head: head, write: { fd, p, n in
            guard full else { return Darwin.write(fd, p, n) }
            calls += 1
            return calls == 1 ? Darwin.write(fd, p, 10) : -1
        })
        try log.append(Self.event(0))
        let before = try Data(contentsOf: log.fileURL)
        full = true
        #expect(throws: (any Error).self) { try log.append(Self.event(1)) }
        #expect(calls == 2)
        #expect(try Data(contentsOf: log.fileURL) == before)
        #expect(log.count == 1)
        full = false
        try log.append(Self.event(2))
        #expect(log.verify())
        #expect(try AuditLog(dir: dir, head: head).chainWarning == nil)
    }

    @Test func cutShortLineIsSealedNotGlued() throws {
        let dir = Self.tmp()
        let head = MemoryChainHead()
        let log = try AuditLog(dir: dir, head: head)
        try log.append(Self.event(0))
        let fh = try FileHandle(forWritingTo: log.fileURL)
        _ = try fh.seekToEnd(); try fh.write(contentsOf: Data(#"{"ts":"2026-12"#.utf8)); try fh.close()
        let reopened = try AuditLog(dir: dir, head: head)
        #expect(reopened.chainWarning == AuditLog.warning)
        try reopened.append(Self.event(1))
        #expect(reopened.verify())
        #expect(try AuditLog(dir: dir, head: head).chainWarning == nil)
    }
}
