import Foundation

/// Something in the window that can be pressed or typed into. `also` holds its other labels, which are checked but not shown.
nonisolated struct ScreenItem: Equatable, Sendable {
    let kind: String
    let name: String
    var focused = false
    var enabled = true
    var also: [String] = []
    /// The website of the page or frame it sits in. Empty when the window shows no page.
    var site = ""
    var outside: ScreenItem { var i = self; i.site = "outside the page"; return i }
}

nonisolated enum ScrollTo: String, Sendable { case up, down, top, bottom }

protocol ScreenControlling: AnyObject {
    /// The title of the window in front in that app, and what is in it. Nil when there is none.
    func look(pid: Int32) async throws -> (window: String, items: [ScreenItem])?
    func press(kind: String, name: String, window: String, pid: Int32) async throws
    func type(_ text: String, field: String, window: String, pid: Int32) async throws
    func scroll(_ to: ScrollTo, pid: Int32) async throws
}

/// ui_items (the buttons or fields in the front window), ui_scroll, and ui_click and ui_type, which always show a card.
/// Return is never pressed, so typed text is only sent or run by the owner.
final class ScreenControl: ActionRunner {
    let tools: Set<String> = ["ui_items", "ui_click", "ui_type", "ui_scroll"]
    nonisolated static let limit = 600
    nonisolated static let longest = 150
    private let windows: any WindowSystem
    private let workspace: any Workspace
    private let screen: any ScreenControlling

    init(windows: any WindowSystem, workspace: any Workspace, screen: any ScreenControlling) {
        self.windows = windows
        self.workspace = workspace
        self.screen = screen
    }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        let app = try AppControl.running(req.args["app"]?.string ?? "", windows: windows, workspace: workspace)
        let name = req.args["name"]?.string ?? "", window = req.args["window"]?.string ?? ""
        do {
            switch req.tool {
            case "ui_items":
                guard let seen = try await screen.look(pid: app.pid) else { throw ActionFailure(message: "no window to read") }
                let fields = req.args["kind"]?.string == "field"
                let items = seen.items.filter { ($0.kind == "field") == fields && !$0.name.isEmpty && $0.name.count <= Self.longest && !(fields && ActionPolicy.isBlockedField($0.name)) }
                return RunOutcome(result: .object(["app": .string(app.name), "items": .array(items.prefix(Self.limit).map {
                    .object(["kind": .string($0.kind), "name": .string($0.name), "focused": .bool($0.focused),
                             "window": .string(Self.label(title: seen.window, site: $0.site))])
                })]), undo: nil)
            case "ui_click":
                guard !ActionPolicy.isBlockedClick(name) else { throw ActionFailure(message: "not allowed") }
                try await screen.press(kind: req.args["kind"]?.string ?? "", name: name, window: window, pid: app.pid)
            case "ui_type":
                let text = req.args["text"]?.string ?? ""
                guard !text.isEmpty, !ActionPolicy.hasControls(text), !ActionPolicy.isBlockedField(name), !ActionPolicy.isTerminal(app.name, app.bundleID) else { throw ActionFailure(message: "not allowed") }
                try await screen.type(text, field: name, window: window, pid: app.pid)
            default:
                guard let to = ScrollTo(rawValue: req.args["direction"]?.string ?? "") else { throw ActionFailure(message: "failed") }
                try await screen.scroll(to, pid: app.pid)
            }
            return RunOutcome(result: .object(["done": .bool(true)]), undo: nil)
        } catch WindowError.needsAccessibility { throw ActionFailure(message: AppControl.needsAccessibility)
        } catch AppControlError.noSuchItem { throw ActionFailure(message: "no such item")
        } catch AppControlError.disabled { throw ActionFailure(message: "that command is greyed out")
        } catch AppControlError.failed { throw ActionFailure(message: "failed") }
    }

    /// The one item the card showed, in the window the card showed. Two alike would leave it to chance, unless the owner's cursor is in one.
    nonisolated static func only(_ items: [ScreenItem], kind: String, name: String, shown: String, title: String) throws -> Int {
        var hits = items.indices.filter { items[$0].kind == kind && items[$0].name == name && sameWindow(shown, label(title: title, site: items[$0].site)) }
        if hits.count > 1, kind == "field" { hits = hits.filter { items[$0].focused } }
        guard !hits.isEmpty else { throw AppControlError.noSuchItem }
        guard hits.count == 1 else { throw ActionFailure(message: "more than one has that name") }
        let item = items[hits[0]]
        // A page can show one word and tell a reader another, so every label counts.
        let blocked = kind == "field" ? ActionPolicy.isBlockedField : ActionPolicy.isBlockedClick
        guard !([item.name] + item.also).contains(where: blocked) else { throw ActionFailure(message: "not allowed") }
        guard item.enabled else { throw AppControlError.disabled }
        return hits[0]
    }

    /// The page writes its title, so a long one is cut and can never push the real website off the card.
    nonisolated static func label(title: String, site: String) -> String {
        site.isEmpty ? String(title.prefix(200)) : "\(title.prefix(max(0, 197 - site.count))) (\(site))"
    }

    /// Titles count things, like "Inbox (3)", so digits may change while the card waits. The website may not.
    nonisolated static func sameWindow(_ a: String, _ b: String) -> Bool {
        func site(_ s: String) -> Substring? { s.range(of: " (", options: .backwards).map { s[$0.upperBound...] }.flatMap { $0.contains { !$0.isNumber && $0 != ")" } ? $0 : nil } }
        return site(a) == site(b) && a.filter { !$0.isNumber } == b.filter { !$0.isNumber }
    }
}
