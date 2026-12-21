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

    static var status: SMAppService.Status { SMAppService.mainApp.status }

    static var isEnabled: Bool { status == .enabled }

    enum Action: Equatable { case register, unregister, none }

    /// What a toggle to `on` must do from `status`. Unregistering an item that isn't registered
    /// throws, so a toggle that is already off in macOS (removed in System Settings) does nothing.
    static func action(on: Bool, status: SMAppService.Status) -> Action {
        if on { return status == .enabled ? .none : .register }
        return status == .enabled || status == .requiresApproval ? .unregister : .none
    }

    static func setEnabled(_ on: Bool) throws {
        guard canRegister(bundleURL: Bundle.main.bundleURL) else { throw LoginItemError.notInstalled }
        switch action(on: on, status: status) {
        case .register:
            try SMAppService.mainApp.register()
            if status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        case .unregister:
            try SMAppService.mainApp.unregister()
        case .none:
            break
        }
    }
}
