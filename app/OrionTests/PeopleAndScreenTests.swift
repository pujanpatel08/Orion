import AppKit
import Contacts
import EventKit
import Foundation
import Testing
@testable import Orion

private final class FakeBook: ContactBook {
    var people = [ContactInfo(name: "Mom", phone: "(555) 010-0100"), ContactInfo(name: "Alan Poe", email: "al@example.com")]
    var error: ContactError?
    func matching(_ name: String) async throws -> [ContactInfo] {
        if let error { throw error }
        return people.filter { $0.name.contains(name) }
    }
}

private final class FakeMessages: MessageSending {
    var sent: [(String, String)] = []
    var called: [String] = []
    func send(_ text: String, to handle: String) async throws { sent.append((text, handle)) }
    func call(_ url: URL) -> Bool { called.append(url.absoluteString); return true }
}

private final class FakeScreen: ScreenReading {
    var apps = [RunningAppInfo(name: "Safari", pid: 1, bundleID: nil)]
    var found: ScreenText? = ScreenText(window: "Moon", selected: "", text: "Far away.")
    var error: WindowError?
    func running() -> [RunningAppInfo] { apps }
    func read(_ app: RunningAppInfo) async throws -> ScreenText? { if let error { throw error }; return found }
}

private func req(_ tool: String, _ args: [String: JSONValue]) -> ActionRequest {
    ActionRequest(callId: "c", requestId: "r", tool: tool, args: .object(args), tier: .confirm, reason: "", summary: "", tainted: false)
}

@MainActor struct PeopleAndScreenTests {
    @Test func aTextGoesToTheNumberOnTheCard() async throws {
        let m = FakeMessages()
        _ = try await PeopleActions(book: FakeBook(), messages: m)
            .run(req("send_message", ["to": .string("Mom"), "handle": .string("(555) 010-0100"), "text": .string("Running \"late\"")]))
        #expect(m.sent.count == 1 && m.sent[0].0 == "Running \"late\"" && m.sent[0].1.hasSuffix("5550100100"))
    }

    @Test func aNumberThatIsNotTheirsIsRefused() async {
        let m = FakeMessages(), a = PeopleActions(book: FakeBook(), messages: m)
        for tool in ["send_message", "start_call"] {
            await #expect(throws: ActionFailure(message: "not that contact")) {
                _ = try await a.run(req(tool, ["to": .string("Mom"), "handle": .string("+19995550000"), "text": .string("hi")]))
            }
        }
        #expect(m.sent.isEmpty && m.called.isEmpty)
    }

    @Test func contactsRefusedSaysWhereTheSwitchIs() async {
        let b = FakeBook()
        b.error = .denied
        await #expect(throws: ActionFailure(message: PeopleActions.denied)) {
            _ = try await PeopleActions(book: b, messages: FakeMessages()).run(req("find_contact", ["name": .string("Mom")]))
        }
    }

    @Test func addressesAndCalls() {
        #expect(PeopleActions.address("(555) 010-0100", region: "US") == "+15550100100")
        #expect(PeopleActions.address("+44 20 7946 0000", region: "US") == "+442079460000")
        #expect(PeopleActions.address("al@example.com") == "al@example.com")
        #expect(PeopleActions.address("call me maybe") == nil)
        #expect(PeopleActions.callURL("+15550100100", video: false)?.absoluteString == "tel:+15550100100")
        #expect(PeopleActions.callURL("al@example.com", video: true)?.scheme == "facetime")
        #expect(PeopleActions.best([("work", "1"), (CNLabelPhoneNumberMobile, "2"), (CNLabelPhoneNumberiPhone, "3")]) == "3")
    }

    @Test func theTextScriptCompiles() {
        var err: NSDictionary?
        #expect(NSAppleScript(source: SystemMessages.source)?.compileAndReturnError(&err) == true, "\(String(describing: err))")
    }

    @Test func readsTheWindowInFront() async throws {
        let s = FakeScreen(), a = ScreenActions(screen: s)
        let out = try await a.run(req("read_screen", [:])).result
        #expect(out["app"]?.string == "Safari" && out["text"]?.string == "Far away.")
        s.error = .needsAccessibility
        await #expect(throws: ActionFailure(message: ScreenActions.needsAccessibility)) { _ = try await a.run(req("read_screen", [:])) }
        s.error = nil
        s.found = nil
        await #expect(throws: ActionFailure(message: "no window to read")) { _ = try await a.run(req("read_screen", [:])) }
    }

    /// The real reader on a window of this process, which needs no permission.
    /// macOS hides every window from readers while the screen is locked, so this can only run unlocked.
    @Test(.enabled(if: (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true, "the screen is locked"))
    func realReaderTakesTextAndSkipsPasswords() async throws {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = "Reader test"
        let label = NSTextField(labelWithString: "The launch is on Friday"), secret = NSSecureTextField(string: "hunter2")
        label.frame = NSRect(x: 10, y: 10, width: 250, height: 20)
        secret.frame = NSRect(x: 10, y: 40, width: 250, height: 20)
        w.contentView?.addSubview(label)
        w.contentView?.addSubview(secret)
        w.makeKeyAndOrderFront(nil)
        defer { w.close() }
        let pid = ProcessInfo.processInfo.processIdentifier
        let found = await Task.detached { SystemScreen.window(pid, titled: "Reader test") }.value
        let got = try #require(found)
        #expect(got.window == "Reader test" && got.text.contains("The launch is on Friday"))
        #expect(!got.text.contains("hunter2") && !got.text.contains("•") && !got.selected.contains("•"))
    }

    @Test func textStopsAtTheLimit() {
        var p = TextPile(limit: 10)
        for s in ["abc", "abc", "  ", "defghijkl", "more"] { p.add(s) }
        #expect(p.pieces == ["abc", "defghi"] && p.full)
    }

    @Test func repeatRules() throws {
        #expect(Repeat("monday,friday") == .on([2, 6]) && Repeat("weekends") == .on([1, 7]))
        #expect(Repeat("hourly") == nil && Repeat("") == nil && Repeat("monday,") == nil)
        let every = try #require(Repeat("biweekly")).rule
        #expect(every.frequency == .weekly && every.interval == 2)
        #expect(try #require(Repeat("weekdays")).rule.daysOfTheWeek?.count == 5)
    }

    @Test func aRepeatingReminderKeepsItsRule() async throws {
        let store = FakeEventStore()
        _ = try await RemindersActions(store: store).run(req("create_reminder", ["title": .string("stretch"), "due": .string("2030-01-01T09:00:00Z"), "repeat": .string("daily")]))
        #expect(Array(store.repeating.values) == [.daily])
    }
}
