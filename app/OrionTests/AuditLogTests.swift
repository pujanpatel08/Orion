import Testing
import Foundation
import Darwin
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

    @Test func headMismatchStartsNewSegment() throws {
        let dir = Self.tmp()
        let head = MemoryChainHead()
        let log = try AuditLog(dir: dir, head: head)
        for n in 0..<3 { try log.append(Self.event(n)) }
        head.set("deadbeef")
        let reopened = try AuditLog(dir: dir, head: head)
        #expect(reopened.chainWarning == "Audit log changed outside Orion.")
        let last = try String(contentsOf: reopened.fileURL, encoding: .utf8).split(separator: "\n").last.map(String.init) ?? ""
        #expect(last.contains(#""event":"chain_reset""#))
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
    @Test func editedLineWarnsOnceThenStaysSealed() throws {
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
        // A later edit above the reset line still shows.
        var again = try String(contentsOf: log.fileURL, encoding: .utf8)
        again = again.replacingOccurrences(of: "Notes", with: "Maps", options: [], range: again.range(of: "Notes"))
        try again.write(to: log.fileURL, atomically: false, encoding: .utf8)
        #expect(!second.verify())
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
