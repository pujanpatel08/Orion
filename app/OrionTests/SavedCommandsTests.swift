import Testing
import Foundation
@testable import Orion

@MainActor @Suite struct SavedCommandsTests {
    final class Rig {
        let file = FileManager.default.temporaryDirectory.appending(path: "orion-saved-\(UUID().uuidString).json")
        let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return c }()
        var t: Date
        var ran: [String] = [], told: [String] = [], busy = false
        init() { t = Date(timeIntervalSince1970: 0); t = at(1, 9, 12) }
        func at(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!   // 9 January is a Friday
        }
        func make() -> SavedCommands {
            SavedCommands(file: file, isBusy: { self.busy }, now: { self.t }, calendar: cal, tell: { self.told.append($0) }, run: { self.ran.append($0) })
        }
        deinit { try? FileManager.default.removeItem(at: file) }
    }

    func req(_ tool: String, _ args: [String: JSONValue] = [:]) -> ActionRequest {
        ActionRequest(callId: "c", requestId: "r", tool: tool, args: .object(args), tier: .auto, reason: "named", summary: "x", tainted: false)
    }

    func schedule(_ s: SavedCommands, _ command: String, _ at: Date, _ rule: String? = nil) async throws -> RunOutcome {
        try await s.run(req("schedule_command", ["command": .string(command), "at": .string(at.ISO8601Format())].merging(rule.map { ["repeat": .string($0)] } ?? [:]) { a, _ in a }))
    }

    @Test func runsOnceWhenDueAndNotWhileBusy() async throws {
        let r = Rig(), s = r.make()
        _ = try await schedule(s, "pause the music", r.at(1, 9, 12, 20))
        s.check(); #expect(r.ran.isEmpty)
        r.t = r.at(1, 9, 12, 21); r.busy = true; s.check(); #expect(r.ran.isEmpty)
        r.busy = false; s.check(); s.check()
        #expect(r.ran == ["pause the music"] && s.contents.commands.isEmpty && r.make().contents.commands.isEmpty)
        await #expect(throws: ActionFailure(message: "failed")) { _ = try await schedule(s, "late", r.at(1, 9, 12)) }
    }

    @Test func twoDueAtOnceGoOneByOne() async throws {
        let r = Rig(), s = r.make()
        _ = try await schedule(s, "b", r.at(1, 9, 13, 1)); _ = try await schedule(s, "a", r.at(1, 9, 13)); _ = try await schedule(s, "a", r.at(1, 9, 13))
        r.t = r.at(1, 9, 13, 5); s.check(); #expect(r.ran == ["a"])
        s.check(); s.check(); #expect(r.ran == ["a", "b"])
    }

    @Test func missedOnesRunWithinAnHourAndAreOnlyMentionedAfter() async throws {
        let r = Rig()
        _ = try await schedule(r.make(), "brief me", r.at(1, 12, 8), "weekdays")
        r.t = r.at(1, 12, 8, 50); let s = r.make(); s.check()
        #expect(r.ran == ["brief me"] && s.contents.commands[0].next == r.at(1, 13, 8))
        r.t = r.at(1, 16, 23); s.check(); s.check()   // a Friday night, after days asleep: said once, not run
        #expect(r.ran.count == 1 && r.told.count == 1 && r.told[0].contains("brief me") && s.contents.commands[0].next == r.at(1, 19, 8))
    }

    @Test func repeatsKeepTheirDay() {
        let r = Rig()
        func next(_ rule: String?, _ first: Date, _ t: Date) -> Date? { SavedCommands.next(.init(id: "x", command: "x", first: first, next: first, rule: rule), after: t, r.cal) }
        #expect(next("monthly", r.at(1, 31, 9), r.at(2, 28, 10)) == r.at(3, 31, 9))
        #expect(next("biweekly", r.at(1, 9, 9), r.at(1, 9, 9)) == r.at(1, 23, 9) && next("weekly", r.at(1, 9, 9), r.at(1, 20, 9)) == r.at(1, 23, 9))
        #expect(next("monday,friday", r.at(1, 9, 9), r.at(1, 9, 9)) == r.at(1, 12, 9) && next("daily", r.at(1, 9, 9), r.at(1, 9, 9, 1)) == r.at(1, 10, 9))
        #expect(next(nil, r.at(1, 9, 9), r.at(1, 9, 9)) == nil && next("hourly", r.at(1, 9, 9), r.at(1, 9, 9)) == nil)
    }

    @Test func undoPutsBackWhatWasThereButNothingThatIsOver() async throws {
        let r = Rig(), s = r.make()
        let set = try await schedule(s, "brief me", r.at(1, 10, 8), "daily")
        _ = try await schedule(s, "quit Slack", r.at(1, 9, 13))
        let cancelled = try await s.run(req("cancel_scheduled", ["id": .string(s.contents.commands[1].id)]))
        r.t = r.at(1, 11, 12)
        try await s.invert(#require(cancelled.undo))
        #expect(s.contents.commands.map(\.command) == ["brief me"] && s.contents.commands[0].next == r.at(1, 12, 8))
        try await s.invert(#require(set.undo))
        #expect(s.contents.commands.isEmpty)
        await #expect(throws: ActionFailure(message: "no such item")) { _ = try await s.run(req("cancel_scheduled", ["id": .string("zz")])) }
    }

    @Test func routinesAnswerToTheirNameOnly() async throws {
        let r = Rig(), s = r.make()
        _ = try await s.run(req("save_routine", ["name": .string("Movie Time"), "command": .string("close Slack")]))
        _ = try await s.run(req("save_routine", ["name": .string("it's go time"), "command": .string("open Slack")]))
        for said in ["movie time", "Hey Orion, movie time.", "Movie time, please", "start my movie time routine", "run movie time"] { #expect(s.command(for: said) == "close Slack", "\(said)") }
        #expect(s.command(for: "It’s go time!") == "open Slack")
        for said in ["", "what movie time is it", "when I say movie time, quit Mail", "orion", "movie"] { #expect(s.command(for: said) == nil, "\(said)") }
        _ = try await s.run(req("save_routine", ["name": .string("movie time"), "command": .string("quit Mail")]))
        #expect(s.contents.routines.count == 2 && r.make().command(for: "movie time") == "quit Mail")
        _ = try await s.run(req("delete_routine", ["id": .string(s.contents.routines[1].id)]))
        #expect(s.command(for: "movie time") == nil)
        #expect(try FileManager.default.attributesOfItem(atPath: r.file.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func aDueCommandIsSilentAtNight() {
        for (hour, aloud) in [(7, false), (8, true), (22, true), (23, false), (0, false)] { #expect(SpeechPolicy.shouldSpeak(origin: .scheduled, setting: .always, hour: hour) == aloud) }
        #expect(SpeechPolicy.shouldSpeak(origin: .wake, setting: .voiceTurns, hour: 2) && !SpeechPolicy.shouldSpeak(origin: .scheduled, setting: .never, hour: 12))
    }

    @Test func aDueCommandLeavesWhatTheOwnerIsTypingAndRoutinesAreSentAsTheirCommand() async {
        let brain = FakeBrain(); brain.replies["chat.send"] = .success(#"{"request_id":"r1"}"#)
        let store = ChatStore(); store.input = "half a sent"
        let chat = ChatController(brain: brain, store: store)
        chat.routine = { $0 == "movie time" ? "close Slack" : nil }
        await chat.runScheduled("pause the music")
        #expect(store.input == "half a sent" && store.origin == .scheduled && brain.calls.last?.params == #"{"origin":"scheduled","text":"pause the music"}"#)
        store.apply(.chatDone(requestId: "r1", droppedSentences: 0), at: .now)
        store.input = "movie time"; await chat.submit()
        #expect(brain.calls.last?.params == #"{"origin":"typed","text":"close Slack"}"# && store.turns.last?.text == "close Slack" && store.input.isEmpty)
    }
}
