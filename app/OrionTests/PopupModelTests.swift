import Testing
import Foundation
@testable import Orion

@Suite struct PopupModelTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    @Test func streamsIntoTheActiveTurn() {
        let m = PopupModel(); m.beginUserTurn("hi", at: t0); m.attachRequest("r1")
        m.apply(.chatDelta(requestId: "r1", text: "Hey."), at: t0)
        m.apply(.chatDelta(requestId: "r1", text: " What's up?"), at: t0)
        m.apply(.chatDone(requestId: "r1", droppedSentences: 0), at: t0)
        #expect(m.turns.map(\.text) == ["hi", "Hey. What's up?"] && m.turns.last?.state == .done && m.activeRequestId == nil)
    }
    @Test func ignoresOtherRequests() {
        let m = PopupModel(); m.beginUserTurn("hi", at: t0); m.attachRequest("r2")
        m.apply(.chatDelta(requestId: "r1", text: "stale"), at: t0)
        #expect(m.turns.map(\.text) == ["hi"])
    }
    @Test func errorShowsMessage() {
        let m = PopupModel(); m.beginUserTurn("hi", at: t0); m.attachRequest("r1")
        m.apply(.chatError(requestId: "r1", message: "My model isn't responding yet. Give it a few seconds and try again."), at: t0)
        #expect(m.turns.last?.state == .error && m.turns.last?.text.hasPrefix("My model") == true)
    }
    @Test func clearsAfter15IdleMinutes() {
        let m = PopupModel(); m.beginUserTurn("hi", at: t0)
        m.prepareForShow(now: t0.addingTimeInterval(899)); #expect(m.turns.count == 1)
        m.prepareForShow(now: t0.addingTimeInterval(900)); #expect(m.turns.isEmpty)
    }
    @Test func connectionLostEndsStreamingTurn() {
        let m = PopupModel(); m.beginUserTurn("hi", at: t0); m.attachRequest("r1")
        m.apply(.chatDelta(requestId: "r1", text: "Half a"), at: t0)
        m.connectionLost(at: t0)
        #expect(m.activeRequestId == nil && m.turns.last?.state == .error)
        #expect(m.turns.last?.text.contains("Lost the brain mid-reply. Ask again in a few seconds.") == true)
        m.connectionLost(at: t0); #expect(m.turns.count == 2)
    }
}
