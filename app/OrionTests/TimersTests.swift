import Testing
import Foundation
@testable import Orion

/// A sleeper the test releases by hand.
@MainActor final class ManualSleeper {
    private var waiting: [CheckedContinuation<Void, Error>] = []
    var started = 0
    func sleep(_ d: Duration) async throws {
        started += 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting.append($0) }
        } onCancel: {}
    }
    func releaseAll() { let w = waiting; waiting = []; w.forEach { $0.resume() } }
}

@MainActor @Suite struct TimersTests {
    func req(_ tool: String, _ args: [String: JSONValue] = [:]) -> ActionRequest {
        ActionRequest(callId: "c", requestId: "r", tool: tool, args: .object(args), tier: .auto, reason: "named", summary: "x", tainted: false)
    }

    func settle(_ until: () -> Bool) async {
        for _ in 0..<200 where !until() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func timerFiresAndSpeaks() async throws {
        let s = ManualSleeper()
        var said: [String] = []
        let t = Timers(sleep: { try await s.sleep($0) }, onDone: { said.append($0) })
        _ = try await t.run(req("set_timer", ["seconds": .number(60), "label": .string("tea")]))
        await settle { s.started == 1 }
        #expect(t.items.count == 1 && said.isEmpty)
        s.releaseAll()
        await settle { !said.isEmpty }
        #expect(said == ["Your tea timer is done."] && t.items.isEmpty)
    }

    @Test func unlabelledTimerSaysItsLength() async throws {
        let s = ManualSleeper()
        var said: [String] = []
        let t = Timers(sleep: { try await s.sleep($0) }, onDone: { said.append($0) })
        _ = try await t.run(req("set_timer", ["seconds": .number(300)]))
        await settle { s.started == 1 }
        s.releaseAll()
        await settle { !said.isEmpty }
        #expect(said == ["Your 5-minute timer is done."])
    }

    @Test func cancelTimerByUndo() async throws {
        let s = ManualSleeper()
        var said: [String] = []
        let t = Timers(sleep: { try await s.sleep($0) }, onDone: { said.append($0) })
        let out = try await t.run(req("set_timer", ["seconds": .number(60)]))
        try await t.invert(try #require(out.undo))
        #expect(t.items.isEmpty)
        s.releaseAll()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(said.isEmpty)
    }

    @Test func listAndCancelNewest() async throws {
        let s = ManualSleeper()
        let t = Timers(sleep: { try await s.sleep($0) })
        _ = try await t.run(req("set_timer", ["seconds": .number(60), "label": .string("a")]))
        _ = try await t.run(req("set_timer", ["seconds": .number(120), "label": .string("b")]))
        let list = try await t.run(req("list_timers"))
        guard case .array(let items)? = list.result["timers"] else { Issue.record("none"); return }
        #expect(items.count == 2 && items[0]["label"]?.string == "a")
        let c = try await t.run(req("cancel_timer"))
        #expect(c.result["cancelled"]?.string == "b" && t.items.map(\.label) == ["a"])
    }

    @Test func cancelUnknownFails() async {
        let t = Timers(sleep: { _ in try await Task.sleep(for: .seconds(100)) })
        do { _ = try await t.run(req("cancel_timer", ["id": .string("nope")])); Issue.record("ok") }
        catch let f as ActionFailure { #expect(f.message == "no such timer") } catch {}
    }
}
