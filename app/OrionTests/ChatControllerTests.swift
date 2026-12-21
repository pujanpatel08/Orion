import Testing
import Foundation
@testable import Orion

@Suite struct ChatControllerTests {
    @Test func submitCancelsActiveRequest() async {
        let b = FakeBrain(); b.replies = ["chat.send": .success(#"{"request_id":"r2"}"#), "chat.cancel": .success(#"{"ok":true}"#)]
        let m = ChatStore(); m.beginUserTurn("first", at: .now); m.attachRequest("r1")
        let c = ChatController(brain: b, store: m); m.input = "  second  "
        await c.submit()
        #expect(b.calls.map(\.method) == ["chat.cancel", "chat.send"])
        #expect(b.calls[1].params == #"{"origin":"typed","text":"second"}"# && m.activeRequestId == "r2" && m.input.isEmpty)
    }
    @Test func emptyInputDoesNothing() async {
        let b = FakeBrain(); let m = ChatStore(); m.input = "   "
        await ChatController(brain: b, store: m).submit()
        #expect(b.calls.isEmpty)
    }
    @Test func rpcErrorBecomesErrorTurn() async {
        let b = FakeBrain(); b.replies = ["chat.send": .failure(.rpc(code: -32602, message: "That's too long for one message. Keep it under 20,000 characters."))]
        let m = ChatStore(); m.input = String(repeating: "x", count: 20_001)
        await ChatController(brain: b, store: m).submit()
        #expect(m.turns.last?.state == .error && m.turns.last?.text.hasPrefix("That's too long") == true)
    }
    @Test func submitSendsTheOpenConversation() async {
        let brain = FakeBrain(); brain.replies["chat.send"] = .success(#"{"request_id":"r1"}"#)
        let store = ChatStore(); store.startNew(id: "s9"); store.input = "hi"
        await ChatController(brain: brain, store: store).submit()
        #expect(brain.calls.last?.params == #"{"origin":"typed","session_id":"s9","text":"hi"}"#)
    }
    @Test func openingAnotherConversationCancelsTheRunningReply() async {
        let brain = FakeBrain()
        brain.replies["chat.send"] = .success(#"{"request_id":"r1"}"#)
        brain.replies["chat.cancel"] = .success(#"{"ok":true}"#)
        brain.replies["chat.session.get"] = .success(#"{"id":"old","messages":[{"role":"user","content":"plan Lisbon","created_at":"2026-12-16T19:30:00.000+00:00"}]}"#)
        let store = ChatStore(); let chat = ChatController(brain: brain, store: store)
        store.input = "hi"; await chat.submit()
        await chat.open("old")
        #expect(brain.calls.map(\.method) == ["chat.send", "chat.cancel", "chat.session.get"])
        #expect(store.sessionId == "old" && store.turns.map(\.text) == ["plan Lisbon"])
        chat.handle(.chatDelta(requestId: "r1", text: "late"))
        #expect(store.turns.map(\.text) == ["plan Lisbon"])
    }
    @Test func goneConversationStartsFreshNextTime() async {
        let brain = FakeBrain(); brain.replies["chat.send"] = .failure(.rpc(code: -32602, message: "That conversation is gone."))
        let store = ChatStore(); store.startNew(id: "gone"); store.input = "hi"
        let chat = ChatController(brain: brain, store: store)
        await chat.submit()
        #expect(store.sessionId == nil && store.turns.last?.state == .error)
        brain.replies["chat.send"] = .success(#"{"request_id":"r2"}"#); store.input = "again"
        await chat.submit()
        #expect(brain.calls.last?.params == #"{"origin":"typed","text":"again"}"#)
    }
    @Test func openingAGoneConversationKeepsTheOpenOne() async {
        let brain = FakeBrain(); brain.replies["chat.session.get"] = .failure(.rpc(code: -32602, message: "That conversation is gone."))
        let store = ChatStore(); store.startNew(id: "s1")
        await ChatController(brain: brain, store: store).open("nope")
        #expect(store.sessionId == "s1" && store.turns.last?.state == .error)
    }
    @Test func newConversationClearsTurns() async {
        let brain = FakeBrain(); brain.replies["chat.session.new"] = .success(#"{"id":"n1"}"#)
        let store = ChatStore(); store.beginUserTurn("old", at: .now)
        await ChatController(brain: brain, store: store).newConversation()
        #expect(store.turns.isEmpty && store.sessionId == "n1")
    }
    @Test func refreshKeepsTheListOnError() async {
        let brain = FakeBrain()
        let store = ChatStore(); let chat = ChatController(brain: brain, store: store)
        brain.replies["chat.sessions.list"] = .success(#"{"sessions":[{"id":"a","started_at":"x","last_activity_at":"y","title":"t"}]}"#)
        await chat.refreshConversations()
        brain.replies["chat.sessions.list"] = .failure(.disconnected)
        await chat.refreshConversations()
        #expect(store.conversations.map(\.id) == ["a"])
    }
}

@Suite struct ChatSessionAdoptionTests {
    @Test func refreshAdoptsTheCurrentConversation() async {
        let brain = FakeBrain()
        brain.replies["chat.sessions.list"] = .success(#"{"sessions":[{"id":"cur","started_at":"2026-12-16T19:30:00.000+00:00","last_activity_at":"2026-12-16T19:31:00.000+00:00","title":"hi"}]}"#)
        let store = ChatStore(); store.beginUserTurn("hi", at: .now)
        await ChatController(brain: brain, store: store).refreshConversations()
        #expect(store.sessionId == "cur")
        let empty = ChatStore()
        await ChatController(brain: brain, store: empty).refreshConversations()
        #expect(empty.sessionId == nil)
    }

    private func card() -> ActionRequest {
        ActionRequest(callId: "c1", requestId: "r1", tool: "quit_app", args: .object(["name": .string("Xcode")]),
                      tier: .confirm, reason: "not_named", summary: "Quit Xcode", tainted: false)
    }

    @Test func turnChangesCancelAWaitingCard() async {
        for change in ["open", "new", "stop"] {
            let brain = FakeBrain()
            brain.replies["chat.session.get"] = .success(#"{"id":"old","messages":[]}"#)
            brain.replies["chat.session.new"] = .success(#"{"id":"s2"}"#)
            brain.replies["chat.cancel"] = .success(#"{"ok":true}"#)
            let confirm = ConfirmationCenter(timeout: .seconds(60))
            let chat = ChatController(brain: brain, store: ChatStore(), confirm: confirm)
            let ask = Task { await confirm.ask(card(), origin: .typed) }
            for _ in 0..<200 where confirm.pending == nil { try? await Task.sleep(for: .milliseconds(5)) }
            #expect(confirm.pending != nil)
            switch change {
            case "open": await chat.open("old")
            case "new": await chat.newConversation()
            default: await chat.stop()
            }
            #expect(await ask.value == .cancelled, "\(change)")
        }
    }
}
