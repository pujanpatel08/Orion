import AppKit
import ApplicationServices

protocol AppControlling: AnyObject {
    func dictionary(_ app: URL) async -> ScriptingDictionary?
    /// Runs a fixed script. `names` and `object` below build it.
    func script(_ source: String, app: String, parameters: [String]) async throws -> String
    func windows(pid: Int32) async throws -> [String]
    /// Every menu command as "File > Export as PDF…". The Apple and Services menus are left out.
    func menus(pid: Int32) async throws -> [String]
    func press(_ path: String, pid: Int32) async throws
}

nonisolated enum AppControlError: Error, Equatable, Sendable { case noSuchItem, disabled, failed }

/// app_items (list what an app holds, its windows, tabs or menu commands), app_read (the text of one thing), app_object (show, play, duplicate or
/// delete one thing by name) and app_menu (choose one menu command). The last two always show a card.
final class AppControl: ActionRunner {
    let tools: Set<String> = ["app_items", "app_read", "app_object", "app_menu"]
    nonisolated static let limit = 1000
    nonisolated static let textLimit = 6000
    nonisolated static let menuLimit = 1500
    static let verbs = ["show": ["show", "reveal", "open"], "play": ["play"], "duplicate": ["duplicate"], "delete": ["delete"]]
    static let needsAccessibility = "Orion needs permission to use other apps' menus and windows. Allow it in \(AppAccess.place)."

    private let workspace: any Workspace
    private let windows: any WindowSystem
    private let control: any AppControlling
    private let browser: any BrowserScripting
    private let bundleID: (URL) -> String?

    init(workspace: any Workspace, windows: any WindowSystem, control: any AppControlling, browser: any BrowserScripting,
         bundleID: @escaping (URL) -> String? = { Bundle(url: $0)?.bundleIdentifier }) {
        self.workspace = workspace
        self.windows = windows
        self.control = control
        self.browser = browser
        self.bundleID = bundleID
    }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        let name = req.args["app"]?.string ?? ""
        do {
            switch req.tool {
            case "app_items": return try await items(app: name, kind: req.args["kind"]?.string ?? "")
            case "app_read": return try await read(app: name, kind: req.args["kind"]?.string ?? "", name: req.args["name"]?.string ?? "")
            case "app_object":
                return try await object(app: name, command: req.args["command"]?.string ?? "", kind: req.args["kind"]?.string ?? "", name: req.args["name"]?.string ?? "")
            default:
                let app = try Self.running(name, windows: windows, workspace: workspace), path = req.args["item"]?.string ?? ""
                guard !ActionPolicy.isBlockedMenu(path) else { throw ActionFailure(message: "not allowed") }
                try await control.press(path, pid: app.pid)
                return RunOutcome(result: .object(["done": .bool(true)]), undo: nil)
            }
        } catch WindowError.needsAccessibility { throw ActionFailure(message: Self.needsAccessibility)
        } catch AppControlError.noSuchItem { throw ActionFailure(message: "no such item")
        } catch AppControlError.disabled { throw ActionFailure(message: "that command is greyed out")
        } catch let e as ActionFailure where e.message.hasPrefix("Orion isn't allowed to control") { throw ActionFailure(message: "automation is off for that app") }
    }

    static func running(_ name: String, windows: any WindowSystem, workspace: any Workspace) throws -> RunningAppInfo {
        let apps = windows.running()
        let app: RunningAppInfo
        if name.isEmpty {
            guard let front = apps.first else { throw ActionFailure(message: "no such app") }
            app = front
        } else {
            guard case .found(let i) = AppNameMatch.resolve(name, among: apps.map(\.name)) else {
                if case .found = AppNameMatch.resolve(name, among: workspace.installedApps().map(\.name)) { throw ActionFailure(message: "that app isn't open") }
                throw ActionFailure(message: "no such app")
            }
            app = apps[i]
        }
        try check(app.name, app.bundleID)
        return app
    }

    /// The policy saw the name that was asked for. This is the app it turned out to be.
    private static func check(_ name: String, _ id: String?) throws {
        guard !ActionPolicy.isPrivateApp(name), !ActionPolicy.privateBundles.contains(where: { id?.lowercased().hasPrefix($0) == true }) else { throw ActionFailure(message: "not allowed") }
    }

    private func installed(_ name: String) async throws -> (name: String, id: String, dictionary: ScriptingDictionary) {
        let apps = workspace.installedApps()
        guard case .found(let i) = AppNameMatch.resolve(name, among: apps.map(\.name)) else { throw ActionFailure(message: "no such app") }
        guard let id = bundleID(apps[i].url), Self.isBundleID(id) else { throw ActionFailure(message: "failed") }
        try Self.check(apps[i].name, id)
        guard let d = await control.dictionary(apps[i].url) else { throw ActionFailure(message: "that app can't be asked that") }
        return (apps[i].name, id, d)
    }

    private func items(app name: String, kind: String) async throws -> RunOutcome {
        let kind = kind.lowercased()
        var app = name, found: [String], total: Int
        switch kind {
        case "tab":
            let open = browser.running().filter { name.isEmpty || $0.displayName.lowercased().contains(name.lowercased()) }
            guard let b = open.first else { throw ActionFailure(message: "no browser is open") }
            do { found = try await browser.tabs(b).map(\.title) } catch is BrowserScriptError { throw ActionFailure(message: "the browser didn't answer") }
            (app, total) = (b.displayName, found.count)
        case "window", "menu item":
            let a = try Self.running(name, windows: windows, workspace: workspace)
            found = kind == "window" ? try await control.windows(pid: a.pid) : try await control.menus(pid: a.pid).filter { !ActionPolicy.isBlockedMenu($0) }
            (app, total) = (a.name, found.count)
        default:
            let a = try await installed(name)
            guard let k = a.dictionary.kind(kind) else { throw ActionFailure(message: "that app can't be asked that") }
            let lines = try await control.script(Self.names(of: k, in: a.id), app: a.name, parameters: []).components(separatedBy: "\n")
            (app, total) = (a.name, Int(lines.first ?? "") ?? 0)
            found = lines.dropFirst().filter { !$0.isEmpty }
        }
        let most = kind == "menu item" ? Self.menuLimit : Self.limit
        return RunOutcome(result: .object(["app": .string(app), "total": .number(Double(total)),
                                           "names": .array(found.prefix(most).map { .string(String($0.prefix(200))) })]), undo: nil)
    }

    private func read(app name: String, kind: String, name item: String) async throws -> RunOutcome {
        let a = try await installed(name)
        let fields = a.dictionary.kind(kind).flatMap { a.dictionary.fields[$0] } ?? []
        guard let k = a.dictionary.kind(kind), fields.contains(where: { $0 != ScriptingDictionary.lock }) else { throw ActionFailure(message: "that app can't be asked that") }
        let out = try await control.script(Self.read(k, fields, in: a.id), app: a.name, parameters: [item])
        switch out {
        case "none": throw ActionFailure(message: "no such item")
        case "many": throw ActionFailure(message: "more than one has that name")
        case "locked": throw ActionFailure(message: "that one is locked")
        default: break
        }
        var left = Self.textLimit, found: [String: JSONValue] = [:]
        for part in out.components(separatedBy: "\u{1E}") {
            let bits = part.components(separatedBy: "\u{1F}")
            guard bits.count == 2, left > 0 else { continue }
            let text = String(bits[1].trimmingCharacters(in: .whitespacesAndNewlines).prefix(left))
            if !text.isEmpty { found[bits[0]] = .string(text); left -= text.count }
        }
        return RunOutcome(result: .object(["app": .string(a.name), "name": .string(item), "fields": .object(found)]), undo: nil)
    }

    private func object(app name: String, command: String, kind: String, name item: String) async throws -> RunOutcome {
        let a = try await installed(name)
        guard let k = a.dictionary.kind(kind), let verb = Self.verbs[command]?.first(where: a.dictionary.commands.contains) else {
            throw ActionFailure(message: "that app can't be asked that")
        }
        let out = try await control.script(Self.object(verb, k, in: a.id, activate: command == "show"), app: a.name, parameters: [item])
        // The card shows only a name, so two alike would leave it to chance which one is deleted.
        if out == "many" { throw ActionFailure(message: "more than one has that name") }
        guard out == "ok" else { throw ActionFailure(message: "no such item") }
        return RunOutcome(result: .object(["done": .bool(true)]), undo: nil)
    }

    nonisolated static func isBundleID(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 46 || $0 == 95 }
    }

    /// The count on the first line, then the names. The kind is a word from the app's own dictionary.
    nonisolated static func names(of kind: String, in id: String) -> String {
        """
        on orionrun()
            tell application id "\(id)"
                set n to count of every \(kind)
                if n is 0 then return "0"
                set m to n
                if m > \(limit) then set m to \(limit)
                set found to name of (every \(kind))
            end tell
            if class of found is not list then set found to {found}
            if (count of found) > m then set found to items 1 thru m of found
            set out to (n as text)
            repeat with f in found
                set t to contents of f
                if t is not missing value then set out to out & linefeed & (t as text)
            end repeat
            return out
        end orionrun
        """
    }

    /// Reads the listed fields of the one thing with that name. The name goes in as a parameter.
    nonisolated static func read(_ kind: String, _ fields: [String], in id: String) -> String {
        let locked = fields.contains(ScriptingDictionary.lock) ? "if \(ScriptingDictionary.lock) of orionItem then return \"locked\"" : ""
        let reads = fields.filter { $0 != ScriptingDictionary.lock }.map { f in
            """
                    try
                        set orionValue to \(f == "text object" ? "content of text object" : f) of orionItem
                        if orionValue is not missing value then set orionOut to orionOut & "\(f)" & orionUnit & (my orionclean(orionValue)) & orionRecord
                    end try
            """
        }.joined(separator: "\n")
        return SystemMail.clean + """
            on orionrun(wanted)
                set orionUnit to character id 31
                set orionRecord to character id 30
                set orionOut to ""
                tell application id "\(id)"
                    set orionCount to count of (every \(kind) whose name is wanted)
                    if orionCount is 0 then return "none"
                    if orionCount is not 1 then return "many"
                    set orionItem to first \(kind) whose name is wanted
                    \(locked)
            \(reads)
                end tell
                return orionOut
            end orionrun
            """
    }

    /// The name goes in as a parameter, never into the source.
    nonisolated static func object(_ verb: String, _ kind: String, in id: String, activate: Bool) -> String {
        """
        on orionrun(wanted)
            tell application id "\(id)"
                set n to count of (every \(kind) whose name is wanted)
                if n is 0 then return "none"
                if n is not 1 then return "many"
                \(activate ? "activate" : "")
                \(verb) (first \(kind) whose name is wanted)
            end tell
            return "ok"
        end orionrun
        """
    }
}

/// Accessibility and AppleScript, off the main thread.
final class SystemAppControl: AppControlling {
    func dictionary(_ app: URL) async -> ScriptingDictionary? { await Task.detached { ScriptingDictionary.load(app) }.value }

    func script(_ source: String, app: String, parameters: [String]) async throws -> String {
        try await ScriptRunner.shared.run(source, app: app, handler: "orionrun", parameters: parameters) ?? ""
    }

    func windows(pid: Int32) async throws -> [String] {
        try await AppAccess.require(pid: pid)
        return await Task.detached {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 2)
            return (Self.value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).map { Self.value($0, kAXTitleAttribute) as? String ?? "" }.filter { !$0.isEmpty }
        }.value
    }

    func menus(pid: Int32) async throws -> [String] {
        try await AppAccess.require(pid: pid)
        return await Task.detached { Self.walk(pid).map(\.path) }.value
    }

    func press(_ path: String, pid: Int32) async throws {
        try await AppAccess.require(pid: pid)
        NSRunningApplication(processIdentifier: pid)?.activate()
        try? await Task.sleep(for: .milliseconds(250))  // a menu command acts on the window in front
        try await Task.detached {
            // The exact line the card showed, once: two alike would leave it to chance.
            let hits = Self.walk(pid).filter { $0.path == path }
            guard hits.count == 1, let item = hits.first?.element else { throw AppControlError.noSuchItem }
            guard Self.value(item, kAXEnabledAttribute) as? Bool != false else { throw AppControlError.disabled }
            let r = AXUIElementPerformAction(item, kAXPressAction as CFString)
            // A command that opens a dialog answers only when the dialog closes.
            guard r == .success || r == .cannotComplete else { throw AppControlError.failed }
        }.value
    }

    nonisolated private static func value(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
    }

    nonisolated private static func children(_ e: AXUIElement) -> [AXUIElement] { value(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }

    nonisolated private static func walk(_ pid: Int32) -> [(path: String, element: AXUIElement)] {
        let app = AXUIElementCreateApplication(pid), end = Date().addingTimeInterval(4)
        AXUIElementSetMessagingTimeout(app, 1)
        guard let bar = value(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        var out: [(String, AXUIElement)] = []
        func visit(_ item: AXUIElement, _ above: String, _ depth: Int) {
            guard depth < 4, Date() < end, out.count < AppControl.menuLimit, let title = value(item, kAXTitleAttribute) as? String, !title.isEmpty, title != "Services" else { return }
            let path = above.isEmpty ? title : above + " > " + title
            let inside = children(item).flatMap(children)
            if inside.isEmpty { if !above.isEmpty { out.append((path, item)) } } else { inside.forEach { visit($0, path, depth + 1) } }
        }
        children(bar as! AXUIElement).dropFirst().forEach { visit($0, "", 0) }  // the first is the Apple menu
        return out
    }
}
