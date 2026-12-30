import AppKit
import CoreAudio
import Foundation

// The seams between the action runners and macOS. Each has a real implementation here or next to
// its runner, and a fake in the tests, so no test touches the owner's apps, volume or clipboard.

nonisolated struct AppInfo: Equatable, Sendable {
    let name: String
    let url: URL
}

nonisolated struct RunningAppInfo: Equatable, Sendable {
    let name: String
    let pid: Int32
    let bundleID: String?
    var url: URL?
}

protocol Workspace: AnyObject {
    func installedApps() -> [AppInfo]
    func running() -> [RunningAppInfo]
    func openApp(_ url: URL) async throws
    func open(_ url: URL) -> Bool
    func reveal(_ url: URL)
    /// Asks the app to quit, the polite way. Never a force quit.
    func terminate(pid: Int32) -> Bool
}

protocol MetadataSearch: AnyObject {
    func search(query: String, kind: String, modifiedWithinDays: Int?, scope: URL, limit: Int) async -> [URL]
}

protocol SystemVolume: AnyObject {
    func volume() -> Int
    func setVolume(_ percent: Int)
    func isMuted() -> Bool
    func setMuted(_ muted: Bool)
}

protocol Pasteboard: AnyObject {
    /// Marked by a password manager as secret or short-lived: never read, never stored.
    var isConcealed: Bool { get }
    func string() -> String?
    func setString(_ s: String)
}

/// NSWorkspace and NSRunningApplication.
final class SystemWorkspace: Workspace {
    func installedApps() -> [AppInfo] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let dirs = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                    "/System/Library/CoreServices/Applications"].map { URL(filePath: $0) }
            + [home.appending(path: "Applications")]
        var out: [AppInfo] = []
        for dir in dirs {
            let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for u in items where u.pathExtension == "app" {
                out.append(AppInfo(name: u.deletingPathExtension().lastPathComponent, url: u))
            }
        }
        return out
    }

    func running() -> [RunningAppInfo] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map {
            RunningAppInfo(name: $0.localizedName ?? "", pid: $0.processIdentifier, bundleID: $0.bundleIdentifier, url: $0.bundleURL)
        }
    }

    func openApp(_ url: URL) async throws {
        // A running app only has to come forward. Waiting for it to answer took almost 3 s with a busy Chrome.
        if let id = Bundle(url: url)?.bundleIdentifier, !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
            bringForward(url)
            return
        }
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    private func bringForward(_ url: URL) {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    func open(_ url: URL) -> Bool { NSWorkspace.shared.open(url) }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    func terminate(pid: Int32) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.terminate() ?? false
    }
}

final class SystemPasteboard: Pasteboard {
    var isConcealed: Bool {
        let types = NSPasteboard.general.types?.map(\.rawValue) ?? []
        return types.contains("org.nspasteboard.ConcealedType") || types.contains("org.nspasteboard.TransientType")
    }

    func string() -> String? { NSPasteboard.general.string(forType: .string) }

    func setString(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}
