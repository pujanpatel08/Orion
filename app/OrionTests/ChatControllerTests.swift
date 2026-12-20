import Testing
import Foundation
@testable import Orion

@Suite struct ChatControllerTests {
    @Test func submitCancelsActiveRequest() async {
        let b = FakeBrain(); b.replies = ["chat.send": .success(#"{"request_id":"r2"}"#), "chat.cancel": .success(#"{"ok":true}"#)]
        let m = PopupModel(); m.beginUserTurn("first", at: .now); m.attachRequest("r1")
        let c = ChatController(brain: b, model: m); m.input = "  second  "
        await c.submit()
        #expect(b.calls.map(\.method) == ["chat.cancel", "chat.send"])
        #expect(b.calls[1].params == #"{"text":"second"}"# && m.activeRequestId == "r2" && m.input.isEmpty)
    }
    @Test func emptyInputDoesNothing() async {
        let b = FakeBrain(); let m = PopupModel(); m.input = "   "
        await ChatController(brain: b, model: m).submit()
        #expect(b.calls.isEmpty)
    }
    @Test func rpcErrorBecomesErrorTurn() async {
        let b = FakeBrain(); b.replies = ["chat.send": .failure(.rpc(code: -32602, message: "That's too long for one message. Keep it under 20,000 characters."))]
        let m = PopupModel(); m.input = String(repeating: "x", count: 20_001)
        await ChatController(brain: b, model: m).submit()
        #expect(m.turns.last?.state == .error && m.turns.last?.text.hasPrefix("That's too long") == true)
    }
}
