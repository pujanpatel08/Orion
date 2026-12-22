import Testing
import Foundation
import SwiftUI
@testable import Orion

@MainActor
struct ConfirmationCenterTests {
    final class Said { var lines: [String] = [] }

    static func card(_ id: String = "c1", summary: String = "Quit Xcode") -> ActionRequest {
        ActionRequest(callId: id, requestId: "r1", tool: "quit_app", args: .object(["name": .string("Xcode")]),
                      tier: .confirm, reason: "not_named", summary: summary, tainted: false)
    }
    func settle(_ until: () -> Bool) async {
        for _ in 0..<200 { if until() { return }; try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func clickRunConfirms() async {
        let c = ConfirmationCenter(timeout: .seconds(60))
        let t = Task { await c.ask(Self.card(), origin: .typed) }
        await settle { c.pending != nil }
        c.click(.yes)
        #expect(await t.value == .confirmed)
        #expect(c.pending == nil)
    }

    @Test func clickCancelDeclines() async {
        let c = ConfirmationCenter(timeout: .seconds(60))
        let t = Task { await c.ask(Self.card(), origin: .wake) }
        await settle { c.pending != nil }
        c.click(.no)
        #expect(await t.value == .declined)
    }

    @Test func spokenAnswerOnlyAppliesToPushToTalkCards() async {
        let c = ConfirmationCenter(timeout: .seconds(60))
        let t = Task { await c.ask(Self.card(), origin: .wake) }
        await settle { c.pending != nil }
        #expect(c.answer(.yes, callId: "c1") == false)
        #expect(c.pending != nil)
        c.cancelAll()
        #expect(await t.value == .cancelled)
        let u = Task { await c.ask(Self.card("c2"), origin: .pushToTalk) }
        await settle { c.pending != nil }
        #expect(c.answer(.yes, callId: "c2") == true)
        #expect(await u.value == .confirmed)
        #expect(c.answer(.yes, callId: "c2") == false)   // nothing waiting
    }

    @Test func pushToTalkCardIsSpoken() async {
        let said = Said()
        let c = ConfirmationCenter(speak: { said.lines.append($0) }, timeout: .seconds(60))
        let t = Task { await c.ask(Self.card(summary: "Quit Xcode"), origin: .pushToTalk) }
        await settle { c.pending != nil }
        #expect(said.lines == ["Want me to quit Xcode? Hold the key and say yes or no."])
        c.click(.no); _ = await t.value
        let t2 = Task { await c.ask(Self.card("c2"), origin: .typed) }
        await settle { c.pending != nil }
        #expect(said.lines.count == 1)   // typed and wake cards are not read out
        c.cancelAll(); _ = await t2.value
    }

    @Test func timeoutSaysLeftIt() async {
        let said = Said()
        let c = ConfirmationCenter(speak: { said.lines.append($0) }, timeout: .seconds(60), sleep: { _ in })
        let out = await c.ask(Self.card(), origin: .pushToTalk)
        #expect(out == .timedOut)
        #expect(c.notice == "Left it.")
        #expect(said.lines.last == "Left it.")
        #expect(c.pending == nil)
    }

    @Test func timeoutOfATypedCardShowsButDoesNotSpeak() async {
        let said = Said()
        let c = ConfirmationCenter(speak: { said.lines.append($0) }, timeout: .seconds(60), sleep: { _ in })
        _ = await c.ask(Self.card(), origin: .typed)
        #expect(c.notice == "Left it.")
        #expect(said.lines.isEmpty)
    }

    @Test func newAskCancelsOld() async {
        let c = ConfirmationCenter(timeout: .seconds(60))
        let first = Task { await c.ask(Self.card("c1"), origin: .typed) }
        await settle { c.pending?.callId == "c1" }
        let second = Task { await c.ask(Self.card("c2"), origin: .typed) }
        #expect(await first.value == .cancelled)
        await settle { c.pending?.callId == "c2" }
        c.click(.yes)
        #expect(await second.value == .confirmed)
    }

    @Test func cancelForACallIdOnlyDropsThatCard() async {
        let c = ConfirmationCenter(timeout: .seconds(60))
        let t = Task { await c.ask(Self.card("c1"), origin: .typed) }
        await settle { c.pending != nil }
        c.cancel(callId: "other")
        #expect(c.pending != nil)
        c.cancel(callId: "c1")
        #expect(await t.value == .cancelled)
    }

    @Test func lowercasedFirstOnlyChangesTheFirstLetter() {
        #expect("Quit Xcode".lowercasedFirst == "quit Xcode")
        #expect("".lowercasedFirst == "")
    }

    @Test func spokenYesAnswersOnlyTheCardTheOwnerSaw() async {
        let c = ConfirmationCenter(timeout: .seconds(60))
        let t = Task { await c.ask(Self.card("c1"), origin: .pushToTalk) }
        await settle { c.pending != nil }
        #expect(c.answer(.yes, callId: "other") == false)
        #expect(c.answer(.yes, callId: nil) == false)
        #expect(c.pending?.callId == "c1")
        c.cancelAll(); _ = await t.value
    }

    @Test func runIsIgnoredForHalfASecond() async {
        var clock = Date(timeIntervalSince1970: 1000)
        let c = ConfirmationCenter(timeout: .seconds(60), now: { clock })
        let t = Task { await c.ask(Self.card(), origin: .typed) }
        await settle { c.pending != nil }
        #expect(c.clickRun() == false && c.pending != nil)
        clock = clock.addingTimeInterval(0.6)
        #expect(c.clickRun() == true)
        #expect(await t.value == .confirmed)
    }

    @Test func announceShowsALineUnlessACardWaits() async {
        let c = ConfirmationCenter(timeout: .seconds(60), sleep: { _ in try await Task.sleep(for: .seconds(60)) })
        c.announce("Your tea timer is done.")
        #expect(c.notice == "Your tea timer is done.")
        let t = Task { await c.ask(Self.card(), origin: .typed) }
        await settle { c.pending != nil }
        #expect(c.notice == nil)
        c.announce("Your 1-minute timer is done.")
        #expect(c.notice == nil)  // the card keeps the space
        c.cancelAll(); _ = await t.value
    }

    @Test func runDelayRestartsWhenThePanelReappears() async {
        var clock = Date(timeIntervalSince1970: 1_000)
        let c = ConfirmationCenter(timeout: .seconds(60), now: { clock })
        let t = Task { await c.ask(Self.card(), origin: .typed) }
        await settle { c.pending != nil }
        clock = clock.addingTimeInterval(5)
        c.panelAppeared()
        #expect(c.clickRun() == false && c.pending != nil)
        clock = clock.addingTimeInterval(0.6)
        #expect(c.clickRun() == true)
        #expect(await t.value == .confirmed)
    }

    @Test func aTimerFiringWhileACardWaitsLeavesItUnanswered() async {
        let c = ConfirmationCenter(timeout: .seconds(60), sleep: { _ in try await Task.sleep(for: .seconds(60)) })
        let t = Task { await c.ask(Self.card(), origin: .pushToTalk) }
        await settle { c.pending != nil }
        c.announce("Your 1-minute timer is done.")
        #expect(c.pending?.callId == "c1" && c.notice == nil)
        c.cancelAll(); _ = await t.value
    }

    @Test func panelShownForATimerIsNotKey() {
        let panel = FloatingPanel { Text("timer") }
        panel.showWithoutFocus()
        defer { panel.orderOut(nil) }
        #expect(!panel.isKeyWindow)
    }
}
