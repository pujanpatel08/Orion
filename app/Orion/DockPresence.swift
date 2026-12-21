import AppKit

/// Orion launches as a menu bar app (LSUIElement). While one of its real windows is open
/// (Settings, memory review, later the chat window) it becomes a normal app: a Dock tile with
/// the running dot and a Cmd-Tab entry. When the last one closes it goes back to the menu bar.
final class DockPresence {
    static let shared = DockPresence()

    struct WindowInfo: Equatable {
        var isVisible: Bool
        var isTitled: Bool
        var isPanel: Bool
    }

    /// The popup is a panel and the menu bar item's window is untitled: neither counts.
    static func policy(for windows: [WindowInfo]) -> NSApplication.ActivationPolicy {
        windows.contains { $0.isVisible && $0.isTitled && !$0.isPanel } ? .regular : .accessory
    }

    private var observers: [NSObjectProtocol] = []

    func start() {
        let center = NotificationCenter.default
        // A window opened while Orion is in the background never becomes key, so also watch it
        // appear on screen (occlusion changes when a window is ordered in or out).
        let names: [Notification.Name] = [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
                                          NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // After willClose the window is still visible; look again once it has gone.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.update() } }
            })
        }
        update()
    }

    func update() {
        let infos = NSApp.windows.map {
            WindowInfo(isVisible: $0.isVisible && !$0.isMiniaturized, isTitled: $0.styleMask.contains(.titled),
                       isPanel: $0 is NSPanel)
        }
        let want = Self.policy(for: infos)
        guard NSApp.activationPolicy() != want else { return }
        NSApp.setActivationPolicy(want)
        // Turning into a normal app leaves it behind the frontmost app; bring the window forward.
        if want == .regular { NSApp.activate() }
    }
}
