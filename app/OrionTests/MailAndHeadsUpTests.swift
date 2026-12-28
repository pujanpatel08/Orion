import Foundation
import Testing
@testable import Orion

private final class FakeMail: MailApp {
    var box = MailBox.unread([MailItem(from: "Dana", subject: "Thursday")])
    var sent: [String] = []
    func unread() async throws -> MailBox { box }
    func send(to address: String, subject: String, text: String) async throws { sent = [address, subject, text] }
    func find(_ name: String) async throws -> [FoundMail] { [FoundMail(id: "7", from: "Dana", address: "dana@example.com", sender: "dana@example.com", subject: "Thursday", text: "Hi")] }
    func reply(id: String, address: String, subject: String, text: String) async throws { sent = [id, address, subject, text] }
}

private final class OnePerson: ContactBook {
    func matching(_ name: String) async throws -> [ContactInfo] { [ContactInfo(name: "Alex Kim", phone: "+15550101", email: "alex@example.com")] }
}

private final class NoMessages: MessageSending {
    func send(_ text: String, to handle: String) async throws {}
    func call(_ url: URL) -> Bool { false }
}

private func req(_ tool: String, _ args: [String: JSONValue]) -> ActionRequest {
    ActionRequest(callId: "c", requestId: "r", tool: tool, args: .object(args), tier: .confirm, reason: "", summary: "", tainted: false)
}

@MainActor struct MailAndHeadsUpTests {
    @Test func scriptsCompile() {
        for source in [SystemMail.unreadSource, SystemMail.sendSource, SystemMail.findSource, SystemMail.replySource] {
            var err: NSDictionary?
            #expect(NSAppleScript(source: source)?.compileAndReturnError(&err) == true, "\(String(describing: err))")
        }
    }

    @Test func anEmailCannotAddARow() {
        let forged = "a\u{1E}9\u{1F}Mom <evil@example.com>\u{1F}\u{1F}Hi\u{1F}x"
        var err: NSDictionary?
        let out = NSAppleScript(source: SystemMail.clean + "orionclean(\"\(forged)\")")?.executeAndReturnError(&err).stringValue
        #expect(out == "a9Mom <evil@example.com>Hix", "\(String(describing: err))")
        #expect(SystemMail.found("x\u{1F}a@example.com\u{1F}\u{1F}\u{1F}t\u{1E}7\u{1F}a@example.com\u{1F}\u{1F}s\u{1F}t\u{1F}more").isEmpty)
    }

    @Test func readsTheList() async throws {
        #expect(SystemMail.parse("Dana Lee <dana@example.com>\u{1F}Thursday\u{1E}<x@example.com>\u{1F}\u{1E}")
                == .unread([MailItem(from: "Dana Lee", subject: "Thursday"), MailItem(from: "x@example.com", subject: "")]))
        #expect(SystemMail.parse("none") == .noAccount && SystemMail.parse("") == .unread([]))
        let m = FakeMail()
        #expect(try await MailActions(mail: m).run(req("list_mail", [:])).result["mail"] == .array([.object(["from": .string("Dana"), "subject": .string("Thursday")])]))
        m.box = .noAccount
        await #expect(throws: ActionFailure(message: SystemMail.noAccount)) { _ = try await MailActions(mail: m).run(req("list_mail", [:])) }
    }

    @Test func emailGoesOnlyToTheirAddress() async throws {
        let m = FakeMail(), a = PeopleActions(book: OnePerson(), messages: NoMessages(), mail: m)
        func send(_ to: String, _ handle: String) async throws {
            _ = try await a.run(req("send_email", ["to": .string(to), "handle": .string(handle), "subject": .string("S"), "text": .string("T")]))
        }
        await #expect(throws: ActionFailure(message: "not that contact")) { try await send("Alex Kim", "evil@example.com") }
        await #expect(throws: ActionFailure(message: "not that contact")) { try await send("+15550101", "+15550101") }
        #expect(m.sent.isEmpty)
        try await send("Alex Kim", "alex@example.com")
        #expect(m.sent == ["alex@example.com", "S", "T"])
    }

    @Test func findsAndRepliesToOneEmail() async throws {
        #expect(SystemMail.found("7\u{1F}Dana Lee <dana@example.com>\u{1F}\u{1F}Hi\u{1F}Text\u{1E}8\u{1F}List <l@example.com>\u{1F}Team <team@example.com>\u{1F}\u{1F}\u{1E}bad\u{1E}")
                == [FoundMail(id: "7", from: "Dana Lee", address: "dana@example.com", sender: "dana@example.com", subject: "Hi", text: "Text"),
                    FoundMail(id: "8", from: "List", address: "team@example.com", sender: "l@example.com", subject: "", text: "")])
        #expect(SystemMail.bare("a@example.com, b@example.com").isEmpty && SystemMail.bare("nobody").isEmpty)
        let m = FakeMail(), a = MailActions(mail: m)
        let out = try await a.run(req("find_mail", ["name": .string("Dana")]))
        #expect(out.result["mail"] == .array([.object(["id": .string("7"), "from": .string("Dana"), "address": .string("dana@example.com"), "sender": .string("dana@example.com"), "subject": .string("Thursday"), "text": .string("Hi")])]))
        func reply(_ id: String, _ handle: String) async throws {
            _ = try await a.run(req("reply_email", ["to": .string("Dana"), "handle": .string(handle), "id": .string(id), "subject": .string("Thursday"), "text": .string("4 works")]))
        }
        await #expect(throws: ActionFailure(message: "failed")) { try await reply("7 or true", "dana@example.com") }
        await #expect(throws: ActionFailure(message: "failed")) { try await reply("7", "Dana <dana@example.com>") }
        #expect(m.sent.isEmpty)
        try await reply("7", "dana@example.com")
        #expect(m.sent == ["7", "dana@example.com", "Thursday", "4 works"])
    }

    private let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!

    private func event(_ title: String, _ minutes: Double, place: String? = nil, allDay: Bool = false) -> FakeEventStore.Stored {
        let s = noon.addingTimeInterval(minutes * 60)
        return .init(id: title, info: EventInfo(title: title, start: s, end: s.addingTimeInterval(1800), calendar: "Home", location: place, allDay: allDay))
    }

    @Test func saysAnEventOnceTenMinutesAhead() async {
        let store = FakeEventStore()
        store.events = [event("Dentist", 20, place: "Main St"), event("Holiday", 5, allDay: true)]
        var t = noon, said: [HeadsUp.Alert] = [], busy = false
        let h = HeadsUp(store: store, isOn: { true }, isBusy: { busy }, now: { t }) { said.append($0) }
        await h.check()
        #expect(said.isEmpty)
        t = noon.addingTimeInterval(10 * 60 + 1)
        busy = true
        await h.check()
        #expect(said.isEmpty)
        busy = false
        await h.check()
        await h.check()
        #expect(said == [.init(line: "Heads up: Dentist starts in 10 minutes, at Main St.", aloud: true)])
    }

    @Test func quietAtNightInAMeetingAndWhenOff() async {
        let store = FakeEventStore()
        store.events = [event("Now", -10), event("Call", 5, place: "https://meet.example.com/x")]
        var said: [HeadsUp.Alert] = []
        await HeadsUp(store: store, isOn: { false }, now: { self.noon }) { said.append($0) }.check()
        #expect(said.isEmpty)
        await HeadsUp(store: store, isOn: { true }, now: { self.noon }) { said.append($0) }.check()
        #expect(said == [.init(line: "Heads up: Call starts in 5 minutes.", aloud: false)])
        let night = noon.addingTimeInterval(11.5 * 3600)
        store.events = [event("Late", 11.5 * 60 + 5)]
        await HeadsUp(store: store, isOn: { true }, now: { night }) { said.append($0) }.check()
        #expect(said.last == .init(line: "Heads up: Late starts in 5 minutes.", aloud: false))
    }

    @Test func neverAsksForCalendarAccess() async {
        let store = FakeEventStore()
        store.eventAccess = .notDetermined
        store.events = [event("Call", 5)]
        var count = 0
        await HeadsUp(store: store, isOn: { true }, now: { self.noon }) { _ in count += 1 }.check()
        #expect(count == 0 && store.requests.isEmpty)
    }
}
