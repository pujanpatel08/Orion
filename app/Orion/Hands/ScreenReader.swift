import AppKit
import ApplicationServices

nonisolated struct ScreenText: Equatable, Sendable {
    var window = ""
    var selected = ""
    var text = ""
}

protocol ScreenReading: AnyObject {
    /// Apps with a Dock icon, the one whose window is in front first. Orion is left out.
    func running() -> [RunningAppInfo]
    /// Nil when the app has no window. Throws `WindowError.needsAccessibility` without the permission.
    func read(_ app: RunningAppInfo) async throws -> ScreenText?
}

/// read_screen: the text of the window in front. It stays on this Mac, and the brain treats it as outside text.
final class ScreenActions: ActionRunner {
    let tools: Set<String> = ["read_screen"]
    static let needsAccessibility = "Orion needs permission to read other apps' windows. Allow it in Privacy & Security → Accessibility."
    private let screen: any ScreenReading

    init(screen: any ScreenReading) { self.screen = screen }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        guard let app = screen.running().first else { throw ActionFailure(message: "no window to read") }
        let found: ScreenText?
        do { found = try await screen.read(app) } catch WindowError.needsAccessibility { throw ActionFailure(message: Self.needsAccessibility) }
        guard let found else { throw ActionFailure(message: "no window to read") }
        return RunOutcome(result: .object(["app": .string(app.name), "window": .string(found.window),
                                           "selected": .string(found.selected), "text": .string(found.text)]), undo: nil)
    }
}

/// Collects pieces of text up to a limit, without repeats that follow each other.
nonisolated struct TextPile {
    let limit: Int
    private(set) var pieces: [String] = []
    private(set) var count = 0
    var full: Bool { count >= limit }
    var text: String { pieces.joined(separator: "\n") }

    init(limit: Int) { self.limit = limit }

    mutating func add(_ raw: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !full, s != pieces.last else { return }
        let piece = String(s.prefix(limit - count))
        pieces.append(piece)
        count += piece.count + 1
    }
}

/// Reads through Accessibility, off the main thread, within a time limit. Password fields are never read.
final class SystemScreen: ScreenReading {
    nonisolated static let limit = 6000
    nonisolated static let seconds = 3.0
    private let windows = SystemWindows()

    func running() -> [RunningAppInfo] { windows.running() }

    func read(_ app: RunningAppInfo) async throws -> ScreenText? {
        guard AXIsProcessTrusted() else {
            // Shows macOS's own question once; the reply says where the switch is.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            throw WindowError.needsAccessibility
        }
        let pid = app.pid
        return await Task.detached { Self.window(pid) }.value
    }

    nonisolated private static func value(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
    }

    nonisolated private static func element(_ e: AXUIElement, _ key: String) -> AXUIElement? {
        guard let v = value(e, key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    nonisolated private static func string(_ e: AXUIElement, _ key: String) -> String { value(e, key) as? String ?? "" }

    nonisolated static func window(_ pid: Int32, titled: String? = nil) -> ScreenText? {
        let end = Date().addingTimeInterval(seconds)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        // Chrome and Electron apps build their page's tree only when a reader asks for it.
        let web = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
        let enhanced = !web && AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) == .success
        defer { if enhanced { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) } }
        let named = titled.flatMap { t in (value(app, kAXWindowsAttribute) as? [AXUIElement])?.first { string($0, kAXTitleAttribute) == t } }
        guard let front = named ?? element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute)
            ?? (value(app, kAXWindowsAttribute) as? [AXUIElement])?.first else { return nil }
        var out = ScreenText(window: string(front, kAXTitleAttribute))
        if let focus = element(app, kAXFocusedUIElementAttribute), string(focus, kAXSubroleAttribute) != kAXSecureTextFieldSubrole {
            out.selected = String(string(focus, kAXSelectedTextAttribute).prefix(limit))
        }
        repeat {
            let page = find("AXWebArea", in: front, until: end)
            var pile = TextPile(limit: limit)
            collect(page ?? front, into: &pile, until: end)
            out.text = pile.text
            // A page that has only just been asked for its text needs a moment.
            if pile.count > 200 || !(web || enhanced) { break }
            Thread.sleep(forTimeInterval: 0.3)
        } while Date() < end
        return out
    }

    nonisolated private static func children(_ e: AXUIElement) -> [AXUIElement] { value(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }

    /// Breadth first: the page itself, not a frame inside it.
    nonisolated private static func find(_ role: String, in root: AXUIElement, until end: Date) -> AXUIElement? {
        var queue = [root], i = 0
        while i < queue.count, i < 1500, Date() < end {
            if string(queue[i], kAXRoleAttribute) == role { return queue[i] }
            queue += children(queue[i])
            i += 1
        }
        return nil
    }

    nonisolated private static let skipped: Set<String> = [kAXMenuBarRole, kAXToolbarRole, kAXScrollBarRole, kAXMenuRole, kAXButtonRole, kAXPopUpButtonRole]

    nonisolated private static func collect(_ e: AXUIElement, into pile: inout TextPile, until end: Date, depth: Int = 0) {
        guard !pile.full, depth < 60, Date() < end else { return }
        let role = string(e, kAXRoleAttribute)
        if skipped.contains(role) || string(e, kAXSubroleAttribute) == kAXSecureTextFieldSubrole { return }
        if [kAXStaticTextRole, kAXTextAreaRole, kAXTextFieldRole].contains(role) {
            pile.add(string(e, kAXValueAttribute))
            if role != kAXTextAreaRole { return }  // static text repeats itself in its children
            if !string(e, kAXValueAttribute).isEmpty { return }
        }
        for c in children(e) { collect(c, into: &pile, until: end, depth: depth + 1) }
    }
}
