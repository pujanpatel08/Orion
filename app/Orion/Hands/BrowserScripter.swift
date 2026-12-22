import AppKit
import Foundation

nonisolated enum Browser: String, CaseIterable, Sendable {
    case chrome, safari
    var displayName: String { self == .chrome ? "Google Chrome" : "Safari" }
    var bundleID: String { self == .chrome ? "com.google.Chrome" : "com.apple.Safari" }
}

nonisolated struct BrowserTab: Equatable, Sendable {
    let windowID: String
    /// Chrome's tab id, or the tab's position in its Safari window.
    let id: String
    let url: String
    let title: String
    let isActive: Bool
}

nonisolated enum BrowserScriptError: Error, Equatable, Sendable { case notAuthorised(Browser), timedOut, failed }

protocol BrowserScripting: AnyObject {
    /// Running browsers, the one in front first. Never launches one.
    func running() -> [Browser]
    /// Every tab, windows front to back.
    func tabs(_ b: Browser) async throws -> [BrowserTab]
    func close(_ t: BrowserTab, in b: Browser) async throws
}

/// Lists and closes tabs with fixed scripts. No text from the owner, the model or a page is ever put
/// into a script: only the ids the browser gave, and only when they are plain digits.
nonisolated final class BrowserScripter: BrowserScripting, @unchecked Sendable {
    static let chromeList = """
        tell application "Google Chrome"
            set out to {}
            repeat with w in windows
                set end of out to {id of w, id of active tab of w, id of tabs of w, URL of tabs of w, title of tabs of w}
            end repeat
            return out
        end tell
        """
    static let safariList = """
        tell application "Safari"
            set out to {}
            repeat with w in (windows whose visible is true)
                set end of out to {id of w, index of current tab of w, index of tabs of w, URL of tabs of w, name of tabs of w}
            end repeat
            return out
        end tell
        """

    /// Nil unless both ids are plain digits.
    static func closeSource(_ t: BrowserTab, in b: Browser) -> String? {
        for id in [t.windowID, t.id] where id.isEmpty || id.count > 20 || !id.allSatisfy({ $0.isASCII && $0.isNumber }) { return nil }
        return switch b {
        case .chrome:
            "tell application \"Google Chrome\" to close (first tab of (first window whose id is \"\(t.windowID)\") whose id is \"\(t.id)\")"
        case .safari: "tell application \"Safari\" to close tab \(t.id) of window id \(t.windowID)"
        }
    }

    /// Long enough for the owner to answer macOS's first "allow control" question.
    static let timeout: TimeInterval = 20

    private let queue = DispatchQueue(label: "dev.pujanpatel08.orion.browser-script")

    func running() -> [Browser] {
        // By window order, not the front app: that is Orion itself when its window is open.
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let order = windows.compactMap { $0[kCGWindowOwnerPID as String] as? pid_t }
        return Browser.allCases.compactMap { b in
            NSRunningApplication.runningApplications(withBundleIdentifier: b.bundleID).first
                .map { (b, order.firstIndex(of: $0.processIdentifier) ?? .max) }
        }.sorted { $0.1 < $1.1 }.map(\.0)
    }

    func tabs(_ b: Browser) async throws -> [BrowserTab] {
        try await execute(b == .chrome ? Self.chromeList : Self.safariList, b) { out in
            Self.items(out).flatMap { w -> [BrowserTab] in
                let f = Self.items(w)
                guard f.count == 5, let win = f[0].stringValue else { return [] }
                let active = f[1].stringValue
                let ids = Self.items(f[2]), urls = Self.items(f[3]), titles = Self.items(f[4])
                guard ids.count == urls.count, ids.count == titles.count else { return [] }
                return ids.indices.compactMap { i in
                    guard let id = ids[i].stringValue else { return nil }
                    return BrowserTab(windowID: win, id: id, url: urls[i].stringValue ?? "",
                                      title: titles[i].stringValue ?? "", isActive: id == active)
                }
            }
        }
    }

    func close(_ t: BrowserTab, in b: Browser) async throws {
        guard let source = Self.closeSource(t, in: b) else { throw BrowserScriptError.failed }
        try await execute(source, b) { _ in }
    }

    private static func items(_ d: NSAppleEventDescriptor) -> [NSAppleEventDescriptor] {
        d.numberOfItems > 0 ? (1...d.numberOfItems).compactMap { d.atIndex($0) } : []
    }

    private func execute<T: Sendable>(_ source: String, _ b: Browser,
                                      _ read: @escaping @Sendable (NSAppleEventDescriptor) -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
            let once = Once(cont)
            queue.async {
                var err: NSDictionary?
                guard let out = NSAppleScript(source: source)?.executeAndReturnError(&err), err == nil else {
                    let n = (err?[NSAppleScript.errorNumber] as? Int) ?? 0
                    once.fail(n == -1743 ? BrowserScriptError.notAuthorised(b) : BrowserScriptError.failed)
                    return
                }
                once.succeed(read(out))
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.timeout) { once.fail(BrowserScriptError.timedOut) }
        }
    }
}

/// Stands in for the browsers in Debug builds and tests.
final class FakeBrowserScripter: BrowserScripting {
    var open: [(browser: Browser, tabs: [BrowserTab])] = []
    var error: Error?
    private(set) var closed: [String] = []

    func running() -> [Browser] { open.map(\.browser) }
    func tabs(_ b: Browser) async throws -> [BrowserTab] {
        if let error { throw error }
        return open.first { $0.browser == b }?.tabs ?? []
    }
    func close(_ t: BrowserTab, in b: Browser) async throws { closed.append("\(b.rawValue) \(t.id)") }
}
