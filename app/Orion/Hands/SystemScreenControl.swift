import AppKit
import ApplicationServices

/// Presses, types and scrolls through Accessibility, off the main thread, within a time limit.
final class SystemScreenControl: ScreenControlling {
    nonisolated private struct Found { let element: AXUIElement; let item: ScreenItem }

    func look(pid: Int32) async throws -> ScreenLook? {
        try await AppAccess.require(pid: pid)
        return await Task.detached { Self.scan(pid).map(\.look) }.value
    }

    func press(_ target: ScreenTarget, pid: Int32) async throws {
        try await AppAccess.require(pid: pid)
        NSRunningApplication(processIdentifier: pid)?.activate()
        try? await Task.sleep(for: .milliseconds(250))
        try await Task.detached {
            let e = try Self.one(pid, target)
            let r = AXUIElementPerformAction(e, kAXPressAction as CFString)
            // A button that opens a dialog answers only when the dialog closes.
            guard r == .success || r == .cannotComplete else { throw AppControlError.failed }
        }.value
    }

    func type(_ text: String, into target: ScreenTarget, pid: Int32) async throws {
        try await AppAccess.require(pid: pid)
        NSRunningApplication(processIdentifier: pid)?.activate()
        try? await Task.sleep(for: .milliseconds(250))
        try await Task.detached { try Self.enter(text, target, pid: pid) }.value
    }

    nonisolated private static func enter(_ text: String, _ target: ScreenTarget, pid: Int32) throws {
        let e = try Self.one(pid, target)
        AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        Thread.sleep(forTimeInterval: 0.15)
        let before = Self.string(e, kAXValueAttribute)
        // Goes in at the cursor, like typing. Web pages often say yes and do nothing, so look.
        if AXUIElementSetAttributeValue(e, kAXSelectedTextAttribute as CFString, text as CFString) == .success {
            for _ in 0..<8 {
                if Self.string(e, kAXValueAttribute) != before { return }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        // Keys go to whatever has the cursor: it must be this field.
        let app = AXUIElementCreateApplication(pid)
        for ch in text {
            // Asked again for every letter: a page can move the cursor while this types.
            guard let focus = Self.element(app, kAXFocusedUIElementAttribute), CFEqual(focus, e), Self.string(focus, kAXSubroleAttribute) != kAXSecureTextFieldSubrole else { throw AppControlError.failed }
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { throw AppControlError.failed }
                let units = Array(String(ch).utf16)
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event.postToPid(pid)
            }
            Thread.sleep(forTimeInterval: 0.004)
        }
        for _ in 0..<10 {
            if Self.string(e, kAXValueAttribute) != before { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw AppControlError.failed
    }

    func scroll(_ to: ScrollTo, pid: Int32) async throws {
        try await AppAccess.require(pid: pid)
        try await Task.detached {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 1)
            guard let window = Self.front(app) else { throw AppControlError.noSuchItem }
            if let area = Self.scrollArea(app, window) {
                switch to {
                case .up, .down:
                    if AXUIElementPerformAction(area, (to == .down ? "AXScrollDownByPage" : "AXScrollUpByPage") as CFString) == .success { return }
                case .top, .bottom:
                    if let bar = Self.element(area, kAXVerticalScrollBarAttribute),
                       AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: to == .top ? 0.0 : 1.0)) == .success { return }
                }
            }
            // Page Up, Page Down, Home and End move the view in every app that scrolls.
            let key: CGKeyCode = switch to { case .up: 116; case .down: 121; case .top: 115; case .bottom: 119 }
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { throw AppControlError.failed }
                event.postToPid(pid)
            }
        }.value
    }

    // MARK: - Looking

    nonisolated private static func value(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
    }
    nonisolated private static func string(_ e: AXUIElement, _ key: String) -> String { value(e, key) as? String ?? "" }
    nonisolated private static func children(_ e: AXUIElement) -> [AXUIElement] { value(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    nonisolated private static func element(_ e: AXUIElement, _ key: String) -> AXUIElement? {
        guard let v = value(e, key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    nonisolated private static func front(_ app: AXUIElement) -> AXUIElement? {
        element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) ?? (value(app, kAXWindowsAttribute) as? [AXUIElement])?.first
    }

    nonisolated private static func one(_ pid: Int32, _ target: ScreenTarget) throws -> AXUIElement {
        guard let seen = scan(pid) else { throw AppControlError.noSuchItem }
        return seen.elements[try ScreenControl.only(target, in: seen.look)]
    }

    nonisolated private static let windowButtons: Set<String> = [kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole, kAXFullScreenButtonSubrole]

    nonisolated private static func kind(_ role: String, _ subrole: String) -> String? {
        switch role {
        case kAXButtonRole: windowButtons.contains(subrole) ? nil : "button"
        case "AXLink": "link"
        case kAXCheckBoxRole: "checkbox"
        case kAXRadioButtonRole: subrole == "AXTabButton" ? "tab" : "option"
        case kAXPopUpButtonRole, kAXMenuButtonRole: "menu"
        case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole: subrole == kAXSecureTextFieldSubrole ? nil : "field"
        default: nil
        }
    }

    nonisolated private static func scan(_ pid: Int32) -> (look: ScreenLook, elements: [AXUIElement])? {
        let end = Date().addingTimeInterval(4)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        // Chrome and Electron apps build their page's tree only when a reader asks for it.
        let web = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
        guard let window = front(app) else { return nil }
        var best = (look: ScreenLook(title: string(window, kAXTitleAttribute), id: CFHash(window)), elements: [AXUIElement]())
        repeat {
            let focus = element(app, kAXFocusedUIElementAttribute)
            var queue = [(window, "", "")], i = 0, found: [Found] = [], page = false
            while i < queue.count, i < 6000, found.count < ScreenControl.limit * 2, Date() < end {
                var (e, site, address) = queue[i]
                i += 1
                let role = string(e, kAXRoleAttribute)
                // A frame inside a page has its own website, and what is in it belongs to that one.
                if role == "AXWebArea" {
                    let url = value(e, "AXURL") as? URL
                    (site, address, page) = (url?.host().flatMap { $0.isEmpty ? nil : $0 } ?? "unknown site", url?.absoluteString ?? "", true)
                }
                if let k = kind(role, string(e, kAXSubroleAttribute)) {
                    let (labels, unsure) = Self.labels(e, field: k == "field")
                    let name = labels.first ?? (k == "field" ? "text" : "")
                    found.append(Found(element: e, item: ScreenItem(kind: k, name: name, focused: focus.map { CFEqual($0, e) } ?? false,
                                                                    enabled: value(e, kAXEnabledAttribute) as? Bool != false, also: Array(labels.dropFirst()), site: site,
                                                                    page: address, unsure: unsure)))
                    if k != "link", k != "tab" { continue }
                }
                queue += children(e).map { ($0, site, address) }
            }
            // The page writes the window's title, so the browser's own buttons say that they are not in it.
            if page { found = found.map { f in f.item.site.isEmpty ? Found(element: f.element, item: f.item.outside) : f } }
            best.look.title = string(window, kAXTitleAttribute)
            (best.look.items, best.elements) = (found.map(\.item), found.map(\.element))
            if found.count > 5 || !web { break }
            Thread.sleep(forTimeInterval: 0.3)  // a page only just asked for its tree needs a moment
        } while Date() < end
        return best
    }

    /// Every label it has, the one to show first, and whether there was too much inside to check it all.
    nonisolated private static func labels(_ e: AXUIElement, field: Bool) -> (all: [String], unsure: Bool) {
        func own(_ e: AXUIElement) -> [String] { [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].map { string(e, $0) } }
        var out = field ? [string(e, kAXTitleAttribute), string(e, kAXDescriptionAttribute)] : own(e), unsure = false
        if let t = element(e, kAXTitleUIElementAttribute) { out += [string(t, kAXValueAttribute), string(t, kAXTitleAttribute)] }
        if field { out.append(string(e, kAXPlaceholderValueAttribute)) } else {
            // In reading order, so that words split over several pieces join up again.
            var stack = Array(children(e).reversed()), count = 0, pieces: [String] = []
            while let next = stack.popLast() {
                count += 1
                if count > 80 { unsure = true; break }
                pieces += own(next).filter { !$0.isEmpty }.prefix(1)
                out += own(next)
                // Static text repeats itself in its children.
                if string(next, kAXRoleAttribute) != kAXStaticTextRole { stack += children(next).reversed() }
            }
            if pieces.count > 1 { out += [pieces.joined(separator: " "), pieces.joined()] }
        }
        out.append(string(e, kAXHelpAttribute))
        var seen: Set<String> = []
        return (out.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.filter { !$0.isEmpty && seen.insert($0).inserted }, unsure)
    }

    /// The one the owner is in, or else the biggest in the window.
    nonisolated private static func scrollArea(_ app: AXUIElement, _ window: AXUIElement) -> AXUIElement? {
        var up = element(app, kAXFocusedUIElementAttribute), steps = 0
        while let e = up, steps < 40 {
            if string(e, kAXRoleAttribute) == kAXScrollAreaRole { return e }
            up = element(e, kAXParentAttribute)
            steps += 1
        }
        var queue = [window], i = 0, best: (AXUIElement, CGFloat)?
        while i < queue.count, i < 800 {
            let e = queue[i]
            i += 1
            if string(e, kAXRoleAttribute) == kAXScrollAreaRole, let v = value(e, kAXSizeAttribute), CFGetTypeID(v) == AXValueGetTypeID() {
                var size = CGSize.zero
                AXValueGetValue(v as! AXValue, .cgSize, &size)
                if size.width * size.height > best?.1 ?? 0 { best = (e, size.width * size.height) }
            }
            queue += children(e)
        }
        return best?.0
    }
}
