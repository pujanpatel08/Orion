import Foundation
import Testing
@testable import Orion

@MainActor private final class FakeScreen: ScreenControlling {
    var items = [ScreenItem(kind: "button", name: "Save", site: "example.com"), ScreenItem(kind: "button", name: ""), ScreenItem(kind: "field", name: "Search", focused: true), ScreenItem(kind: "field", name: "Password")]
    var did: [String] = []
    func look(pid: Int32) async throws -> (window: String, items: [ScreenItem])? { ("Trip", items) }
    func press(kind: String, name: String, window: String, pid: Int32) async throws { did.append("press \(name)") }
    func type(_ text: String, field: String, window: String, pid: Int32) async throws { did.append("type \(text) in \(field)") }
    func scroll(_ to: ScrollTo, pid: Int32) async throws { did.append("scroll \(to.rawValue)") }
}

@MainActor @Suite struct ScreenControlTests {
    private let screen = FakeScreen(), windows = FakeAppWindows()
    private func run(_ tool: String, _ args: [String: String]) async throws -> JSONValue {
        let a = ScreenControl(windows: windows, workspace: FakeInstalled(), screen: screen)
        return try await a.run(ActionRequest(callId: "c", requestId: "r", tool: tool, args: .object(args.mapValues { .string($0) }), tier: .auto,
                                             reason: "ok", summary: "x", tainted: false)).result
    }

    @Test func listsNamedThingsAndNoPrivateFields() async throws {
        let b = try await run("ui_items", ["kind": "button"])
        #expect(b["items"] == .array([.object(["kind": .string("button"), "name": .string("Save"), "focused": .bool(false), "window": .string("Trip (example.com)")])]))
        let f = try await run("ui_items", ["app": "Music", "kind": "field"])
        #expect(f["items"] == .array([.object(["kind": .string("field"), "name": .string("Search"), "focused": .bool(true), "window": .string("Trip")])]))
    }

    @Test func refusesHereToo() async throws {
        let no = ActionFailure(message: "not allowed")
        await #expect(throws: no) { _ = try await run("ui_click", ["app": "Music", "kind": "button", "name": "Buy now", "window": "x"]) }
        await #expect(throws: no) { _ = try await run("ui_type", ["app": "Music", "name": "PIN", "window": "x", "text": "1"]) }
        await #expect(throws: no) { _ = try await run("ui_type", ["app": "Music", "name": "Search", "window": "x", "text": "a\nb"]) }
        await #expect(throws: no) { _ = try await run("ui_items", ["app": "Passwords", "kind": "button"]) }
        windows.apps = [RunningAppInfo(name: "Shell", pid: 9, bundleID: "com.googlecode.iterm2")]
        await #expect(throws: no) { _ = try await run("ui_type", ["app": "Shell", "name": "text", "window": "x", "text": "ls"]) }
        #expect(screen.did.isEmpty)
        _ = try await run("ui_scroll", ["direction": "down"])
        #expect(screen.did == ["scroll down"])
    }

    @Test func theWebsiteAlwaysShowsAndMustNotChange() {
        let long = ScreenControl.label(title: String(repeating: "a", count: 500) + " (bank.example)", site: "evil.example")
        #expect(long.hasSuffix(" (evil.example)") && long.count <= 200)
        #expect(ScreenControl.sameWindow("Inbox (3)", "Inbox (12)") && ScreenControl.sameWindow("(3) Mail (a1.example)", "(4) Mail (a1.example)"))
        #expect(!ScreenControl.sameWindow("Mail (a1.example)", "Mail (a2.example)") && !ScreenControl.sameWindow("Mail (a.example)", "Mail"))
    }

    @Test func onlyTheOneTheCardShowed() throws {
        func only(_ items: [ScreenItem], _ kind: String = "button", _ name: String = "Save", shown: String = "Inbox (3)", now: String = "Inbox (4)") throws -> Int {
            try ScreenControl.only(items, kind: kind, name: name, shown: shown, title: now)
        }
        let save = ScreenItem(kind: "button", name: "Save")
        #expect(try only([ScreenItem(kind: "link", name: "Save"), save]) == 1)
        #expect(throws: AppControlError.noSuchItem) { try only([save], now: "Other") }
        #expect(throws: AppControlError.noSuchItem) { try only([]) }
        #expect(throws: ActionFailure(message: "more than one has that name")) { try only([save, save]) }
        #expect(throws: AppControlError.disabled) { try only([ScreenItem(kind: "button", name: "Save", enabled: false)]) }
        #expect(throws: ActionFailure(message: "not allowed")) { try only([ScreenItem(kind: "button", name: "Save", also: ["Buy now"])]) }
        // The same button in a page and in a frame from another website: only the one whose website was on the card.
        let page = ScreenItem(kind: "button", name: "Save", site: "good.example"), frame = ScreenItem(kind: "button", name: "Save", site: "evil.example")
        #expect(try only([page, frame], shown: "Inbox (3) (evil.example)") == 1)
        #expect(throws: AppControlError.noSuchItem) { try only([frame], shown: "Inbox (3) (good.example)") }
        #expect(throws: AppControlError.noSuchItem) { try only([frame], shown: "Inbox (3)") }
        let a = ScreenItem(kind: "field", name: "text"), b = ScreenItem(kind: "field", name: "text", focused: true)
        #expect(try only([a, b], "field", "text") == 1)
    }
}
