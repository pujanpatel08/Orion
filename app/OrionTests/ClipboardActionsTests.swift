import Testing
import Foundation
@testable import Orion

final class FakeBoard: Pasteboard {
    var text: String?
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
}
