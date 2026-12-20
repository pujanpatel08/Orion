import Foundation
import ServiceManagement

enum LoginItemError: Error, Equatable, LocalizedError {
    case notInstalled

    var errorDescription: String? { "Install to /Applications to enable." }
}

/// Opening Orion at login. Only the signed copy in /Applications may register: a login item that
/// points at a build folder would launch a Debug build (or nothing, once the folder is cleaned).
enum LoginItem {
    static let installedPath = "/Applications/Orion.app"

    static func canRegister(bundleURL: URL) -> Bool {
        var path = bundleURL.standardizedFileURL.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path == installedPath
    }

    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// True when macOS needs the owner to allow Orion in System Settings > General > Login Items.
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    static func setEnabled(_ on: Bool) throws {
        guard canRegister(bundleURL: Bundle.main.bundleURL) else { throw LoginItemError.notInstalled }
        if on {
            try SMAppService.mainApp.register()
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
