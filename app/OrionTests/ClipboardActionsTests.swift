import Testing
import Foundation
@testable import Orion

final class FakeBoard: Pasteboard {
    var text: String?
    var concealed = false
    var isConcealed: Bool { concealed }
    func string() -> String? { text }
    func setString(_ s: String) { text = s }
}

@MainActor @Suite struct ClipboardActionsTests {
    func req(_ tool: String, _ args: [String: JSONValue] = [:]) -> ActionRequest {
        ActionRequest(callId: "c", requestId: "r", tool: tool, args: .object(args), tier: .auto, reason: "named", summary: "x", tainted: false)
    }

    @Test func clipboardWriteUndoRestores() async throws {
        let b = FakeBoard(); b.text = "old"
        let c = ClipboardActions(board: b)
        let out = try await c.run(req("clipboard_write", ["text": .string("hello world")]))
        #expect(b.text == "hello world")
        try await c.invert(try #require(out.undo))
        #expect(b.text == "old")
    }

    @Test func undoOfAnEmptyClipboardRestoresEmpty() async throws {
        let b = FakeBoard()
        let c = ClipboardActions(board: b)
        let out = try await c.run(req("clipboard_write", ["text": .string("x")]))
        try await c.invert(try #require(out.undo))
        #expect(b.text == "")
    }

    @Test func clipboardReadCaps() async throws {
        let b = FakeBoard(); b.text = String(repeating: "a", count: 9000)
        let out = try await ClipboardActions(board: b).run(req("clipboard_read"))
        #expect(out.result["text"]?.string?.count == 4000)
    }

    @Test func concealedClipboardIsNeverReadOrStored() async throws {
        let b = FakeBoard(); b.text = "hunter2"; b.concealed = true
        let c = ClipboardActions(board: b)
        await #expect(throws: ActionFailure.self) { _ = try await c.run(self.req("clipboard_read")) }
        let out = try await c.run(req("clipboard_write", ["text": .string("hi")]))
        #expect(out.undo == nil)
        #expect(b.text == "hi")
    }

    @Test func clipboardWriteJournalHoldsNoClipboardText() async throws {
        let b = FakeBoard(); b.text = "secret old text"
        let c = ClipboardActions(board: b)
        let out = try await c.run(req("clipboard_write", ["text": .string("new")]))
        let f = FileManager.default.temporaryDirectory.appending(path: "orion-undo-\(UUID().uuidString)/undo.json")
        let j = UndoJournal(file: f)
        j.push(try #require(out.undo))
        j.push(UndoRecord(id: "v", summary: "v", kind: .restoreVolume, payload: .object(["level": .number(3)])))
        let disk = try String(contentsOf: f, encoding: .utf8)
        #expect(!disk.contains("secret old text"))
        #expect(disk.contains("restoreVolume"))
        // In memory the clipboard undo still works, but a restart forgets it.
        #expect(j.records.count == 2)
        #expect(UndoJournal(file: f).records.map(\.kind) == [.restoreVolume])
    }
}
