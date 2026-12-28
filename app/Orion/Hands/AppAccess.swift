import AppKit
import ApplicationServices

/// macOS 27.3 gives control of other apps one app at a time (Privacy & Security → System & App Protection
/// Override). Orion asks only for the app it needs, never for the whole Mac.
nonisolated enum AppAccess {
    static let place = "Privacy & Security → System & App Protection Override"

    static func options(_ bundleID: String?, ask: Bool) -> [String: Any] {
        var out: [String: Any] = ["AXTrustedCheckOptionPrompt": ask]
        if #available(macOS 27.3, *), let bundleID { out[kAXTrustedCheckOptionTargetBundleIdentifier as String] = bundleID }
        return out
    }

    /// The answer for one app. The check is only advice, and an app set to Ask First is asked by the first
    /// request, so when it says no, one small request decides.
    static func allowed(pid: Int32) async -> Bool {
        await Task.detached {
            if AXIsProcessTrustedWithOptions(options(bundleID(pid), ask: false) as CFDictionary) { return true }
            guard AXIsProcessTrusted() else { return false }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 2)
            var role: CFTypeRef?
            return AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &role) == .success
        }.value
    }

    /// Shows macOS's own question about this one app. The answer comes later.
    static func ask(pid: Int32) { _ = AXIsProcessTrustedWithOptions(options(bundleID(pid), ask: true) as CFDictionary) }

    static func require(pid: Int32) async throws {
        guard await !allowed(pid: pid) else { return }
        ask(pid: pid)
        throw WindowError.needsAccessibility
    }

    private static func bundleID(_ pid: Int32) -> String? { NSRunningApplication(processIdentifier: pid)?.bundleIdentifier }
}
