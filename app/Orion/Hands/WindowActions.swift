import AppKit
import ApplicationServices

nonisolated enum WindowMove: String, CaseIterable, Sendable {
    case minimize, minimizeAll = "minimize_all", hide, maximize, fullscreen, left, right, center

    /// The part of the screen the window should fill, in the same coordinates as `screen`.
    func frame(in screen: CGRect, window: CGSize) -> CGRect? {
        switch self {
        case .maximize: screen
        case .left: CGRect(x: screen.minX, y: screen.minY, width: (screen.width / 2).rounded(), height: screen.height)
        case .right: CGRect(x: screen.midX.rounded(), y: screen.minY, width: (screen.width / 2).rounded(), height: screen.height)
        case .center:
            CGRect(x: (screen.midX - min(window.width, screen.width) / 2).rounded(), y: (screen.midY - min(window.height, screen.height) / 2).rounded(),
                   width: min(window.width, screen.width), height: min(window.height, screen.height))
        default: nil
        }
    }
}

nonisolated enum WindowError: Error, Equatable, Sendable { case needsAccessibility, noWindow, failed }

protocol WindowSystem: AnyObject {
    /// Apps with a Dock icon, the one whose window is in front first. Orion is left out.
    func running() -> [RunningAppInfo]
    /// True when the window did what was asked; false when the app could only be hidden instead.
    func move(_ m: WindowMove, app: RunningAppInfo, onlyFront: Bool) async throws -> Bool
    func hide(pid: Int32) async -> Bool
}

/// window: minimize, hide, fill the screen or half of it. An app that is not running is an error, never launched.
final class WindowActions: ActionRunner {
    let tools: Set<String> = ["window"]
    static let needsAccessibility = "Orion needs permission to move windows. Allow it in Privacy & Security → Accessibility."
    private let system: any WindowSystem

    init(system: any WindowSystem) { self.system = system }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        guard let move = WindowMove(rawValue: req.args["action"]?.string ?? "") else { throw ActionFailure(message: "failed") }
        let done = RunOutcome(result: .object(["done": .bool(true)]), undo: nil)
        if move == .minimizeAll {
            for app in system.running() { _ = await system.hide(pid: app.pid) }
            return done
        }
        let name = (req.args["app"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let apps = system.running()
        let app: RunningAppInfo
        if name.isEmpty {
            guard let front = apps.first else { throw ActionFailure(message: "no window to move") }
            app = front
        } else {
            guard case .found(let i) = AppNameMatch.resolve(name, among: apps.map(\.name)) else { throw ActionFailure(message: "no such app") }
            app = apps[i]
        }
        if move == .hide {
            guard await system.hide(pid: app.pid) else { throw ActionFailure(message: "failed") }
            return done
        }
        do {
            let exact = try await system.move(move, app: app, onlyFront: name.isEmpty)
            return exact ? done : RunOutcome(result: .object(["done": .bool(true), "hidden": .bool(true)]), undo: nil)
        } catch let e as WindowError {
            switch e {
            case .needsAccessibility: throw ActionFailure(message: Self.needsAccessibility)
            case .noWindow: throw ActionFailure(message: "no window to move")
            case .failed: throw ActionFailure(message: "failed")
            }
        }
    }
}

/// Accessibility when the owner allowed it. Without it Chrome and Safari still take window commands by
/// script, and any other app can be hidden but not minimized.
final class SystemWindows: WindowSystem {
    func running() -> [RunningAppInfo] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let order = list.filter { ($0[kCGWindowLayer as String] as? Int) == 0 }.compactMap { $0[kCGWindowOwnerPID as String] as? pid_t }
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .map { ($0, order.firstIndex(of: $0.processIdentifier) ?? .max) }.sorted { $0.1 < $1.1 }
            .map { RunningAppInfo(name: $0.0.localizedName ?? "", pid: $0.0.processIdentifier, bundleID: $0.0.bundleIdentifier) }
    }

    /// `NSRunningApplication.hide()` answers false even when the app does hide, so look at the app itself.
    func hide(pid: Int32) async -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        if app.isHidden { return true }
        app.hide()
        for _ in 0..<20 {
            if app.isHidden { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return app.isHidden
    }

    func move(_ m: WindowMove, app: RunningAppInfo, onlyFront: Bool) async throws -> Bool {
        if AXIsProcessTrusted() {
            try accessibility(m, pid: app.pid, onlyFront: onlyFront)
            return true
        }
        if let browser = Browser.allCases.first(where: { $0.bundleID == app.bundleID }),
           let source = Self.source(m, browser, screen: Self.topLeft(NSScreen.main), onlyFront: onlyFront) {
            do {
                try await ScriptRunner.shared.run(source, app: browser.displayName)
                return true
            } catch {
                guard m == .minimize else { throw error }  // a refused or failed minimize can still hide, below
            }
        }
        if m == .minimize {
            guard await hide(pid: app.pid) else { throw WindowError.failed }
            return false
        }
        // Shows macOS's own question once; the reply says where the switch is.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        throw WindowError.needsAccessibility
    }

    /// The usable part of a screen, measured from the top left as windows are.
    static func topLeft(_ screen: NSScreen?) -> CGRect {
        guard let screen, let primary = NSScreen.screens.first else { return CGRect(x: 0, y: 25, width: 1440, height: 850) }
        let f = screen.visibleFrame
        return CGRect(x: f.minX, y: primary.frame.maxY - f.maxY, width: f.width, height: f.height)
    }

    /// Only numbers this code worked out go into a script.
    nonisolated static func source(_ m: WindowMove, _ b: Browser, screen: CGRect, onlyFront: Bool) -> String? {
        let app = b.displayName, flag = b == .chrome ? "minimized" : "miniaturized"
        if m == .minimize {
            return onlyFront ? "tell application \"\(app)\" to set \(flag) of front window to true"
                : "tell application \"\(app)\" to set \(flag) of (every window whose visible is true) to true"
        }
        guard m != .center, let f = m.frame(in: screen, window: screen.size) else { return nil }
        return """
            tell application "\(app)"
                activate
                set \(flag) of front window to false
                set bounds of front window to {\(Int(f.minX)), \(Int(f.minY)), \(Int(f.maxX)), \(Int(f.maxY))}
            end tell
            """
    }

    private func accessibility(_ m: WindowMove, pid: Int32, onlyFront: Bool) throws {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 2)
        func value(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
        }
        func element(_ key: String) -> AXUIElement? {
            guard let v = value(app, key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
            return (v as! AXUIElement)
        }
        let all = (value(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        guard let front = element(kAXFocusedWindowAttribute) ?? element(kAXMainWindowAttribute) ?? all.first else { throw WindowError.noWindow }
        if m == .minimize {
            let results = (onlyFront ? [front] : all).map { AXUIElementSetAttributeValue($0, kAXMinimizedAttribute as CFString, kCFBooleanTrue) }
            guard results.contains(.success) else { throw WindowError.failed }
            return
        }
        AXUIElementSetAttributeValue(front, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        NSRunningApplication(processIdentifier: pid)?.activate()
        if m == .fullscreen {
            guard AXUIElementSetAttributeValue(front, "AXFullScreen" as CFString, kCFBooleanTrue) == .success else { throw WindowError.failed }
            return
        }
        var size = CGSize.zero, origin = CGPoint.zero
        if let v = value(front, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &size) }
        if let v = value(front, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &origin) }
        let mid = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
        let screens = NSScreen.screens.map(Self.topLeft)
        let screen = screens.first { $0.contains(mid) } ?? Self.topLeft(NSScreen.main)
        guard var f = m.frame(in: screen, window: size) else { throw WindowError.failed }
        guard let pos = AXValueCreate(.cgPoint, &f.origin), let sz = AXValueCreate(.cgSize, &f.size) else { throw WindowError.failed }
        // Size, place, size again: macOS trims a size that would not fit where the window was.
        AXUIElementSetAttributeValue(front, kAXSizeAttribute as CFString, sz)
        let moved = AXUIElementSetAttributeValue(front, kAXPositionAttribute as CFString, pos)
        AXUIElementSetAttributeValue(front, kAXSizeAttribute as CFString, sz)
        guard moved == .success else { throw WindowError.failed }
    }
}
