import AppKit
import SwiftUI

/// Opens the Settings window. Orion is an agent app (no Dock presence while running), so it
/// activates itself first or the window would open behind the frontmost app.
final class SettingsWindow {
    private var window: NSWindow?

    var isOpen: Bool { window?.isVisible ?? false }

    func show() {
        NSApp.activate()
        if let window {
            window.makeKeyAndOrderFront(nil)
            DockPresence.shared.update()
            return
        }
        let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
        w.title = "Orion Settings"
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.center()
        w.makeKeyAndOrderFront(nil)
        window = w
        DockPresence.shared.update()
    }

    func close() { window?.close() }
}
