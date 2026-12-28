import Foundation
import Testing
@testable import Orion

@MainActor private final class FakeScreen: ScreenControlling {
    var seen = ScreenLook(title: "Trip", id: 7, items: [
        ScreenItem(kind: "button", name: "Save", site: "example.com", page: "https://example.com/a"), ScreenItem(kind: "button", name: ""),
        ScreenItem(kind: "field", name: "Search", focused: true), ScreenItem(kind: "field", name: "Password")])
    var did: [String] = [], targets: [ScreenTarget] = []
    func look(pid: Int32) async throws -> ScreenLook? { seen }
    func press(_ t: ScreenTarget, pid: Int32) async throws { targets.append(t); did.append("press \(t.name)") }
    func type(_ text: String, into t: ScreenTarget, pid: Int32) async throws { targets.append(t); did.append("type \(text) in \(t.name)") }
    func scroll(_ to: ScrollTo, pid: Int32) async throws { did.append("scroll \(to.rawValue)") }
}

@MainActor @Suite struct ScreenControlTests {
    private let screen = FakeScreen(), windows = FakeAppWindows()
    private let control: ScreenControl
    init() { control = ScreenControl(windows: windows, workspace: FakeInstalled(), screen: screen) }

    private func run(_ tool: String, _ args: [String: String]) async throws -> JSONValue {
        try await control.run(ActionRequest(callId: "c", requestId: "r", tool: tool, args: .object(args.mapValues { .string($0) }), tier: .auto,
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

    @Test func aClickIsTiedToWhatWasLookedAt() async throws {
        let click = ["app": "Music", "kind": "button", "name": "Save", "window": "Trip (example.com)"], gone = ActionFailure(message: "no such item")
        await #expect(throws: gone) { _ = try await run("ui_click", click) }  // nothing was looked at yet
        _ = try await run("ui_items", ["app": "Music", "kind": "button"])
        await #expect(throws: gone) { _ = try await run("ui_click", click.merging(["window": "Trip (bank.example)"]) { $1 }) }
        _ = try await run("ui_click", click)
        #expect(screen.targets == [ScreenTarget(kind: "button", name: "Save", shown: "Trip (example.com)", id: 7, page: "https://example.com/a")])
        screen.seen.items.append(ScreenItem(kind: "button", name: "Save", site: "example.com", page: "https://example.com/b"))
        _ = try await run("ui_items", ["app": "Music", "kind": "button"])
        await #expect(throws: ActionFailure(message: "more than one has that name")) { _ = try await run("ui_click", click) }
    }

    @Test func theWebsiteAlwaysShowsAndMustNotChange() {
        let long = ScreenControl.label(title: String(repeating: "a", count: 500) + " (bank.example)", site: "evil.example")
        #expect(long.hasSuffix(" (evil.example)") && long.count <= 200)
        for (a, b) in [("Inbox (3)", "Inbox (12)"), ("(3) Mail (a1.example)", "(4) Mail (a1.example)"), ("Inbox (3) (a.example)", "Inbox (4) (a.example)")] {
            #expect(ScreenControl.sameWindow(a, b), "\(a)")
        }
        for (a, b) in [("Mail (a1.example)", "Mail (a2.example)"), ("Mail (a.example)", "Mail"), ("Account 1", "Account 2"), ("Order 10 (3)", "Order 11 (3)")] {
            #expect(!ScreenControl.sameWindow(a, b), "\(a)")
        }
    }

    @Test func onlyTheOneTheCardShowed() throws {
        func only(_ items: [ScreenItem], _ kind: String = "button", _ name: String = "Save", shown: String = "Inbox (3)", now: String = "Inbox (4)", id: UInt = 1, page: String = "") throws -> Int {
            try ScreenControl.only(ScreenTarget(kind: kind, name: name, shown: shown, id: 1, page: page), in: ScreenLook(title: now, id: id, items: items))
        }
        let save = ScreenItem(kind: "button", name: "Save"), gone = AppControlError.noSuchItem, no = ActionFailure(message: "not allowed")
        #expect(try only([ScreenItem(kind: "link", name: "Save"), save]) == 1)
        #expect(throws: gone) { try only([save], now: "Other") }
        #expect(throws: gone) { try only([save], id: 2) }  // another window with the same title
        #expect(throws: gone) { try only([]) }
        #expect(throws: ActionFailure(message: "more than one has that name")) { try only([save, save]) }
        #expect(throws: AppControlError.disabled) { try only([ScreenItem(kind: "button", name: "Save", enabled: false)]) }
        #expect(throws: no) { try only([ScreenItem(kind: "button", name: "Save", also: ["Buy now"])]) }
        #expect(throws: no) { try only([ScreenItem(kind: "button", name: "Save", unsure: true)]) }
        // The same button in a page and in a frame from another website: only the one whose website was on the card.
        let page = ScreenItem(kind: "button", name: "Save", site: "good.example", page: "g"), frame = ScreenItem(kind: "button", name: "Save", site: "evil.example", page: "e")
        #expect(try only([page, frame], shown: "Inbox (3) (evil.example)", page: "e") == 1)
        #expect(throws: gone) { try only([frame], shown: "Inbox (3) (good.example)", page: "g") }
        #expect(throws: gone) { try only([page], shown: "Inbox (3) (good.example)", page: "g2") }  // same site, another page
        let a = ScreenItem(kind: "field", name: "text"), b = ScreenItem(kind: "field", name: "text", focused: true)
        #expect(try only([a, b], "field", "text") == 1)
    }
}
