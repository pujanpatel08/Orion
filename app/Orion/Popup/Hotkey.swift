import AppKit
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    /// Cmd+Option+O. Taken elsewhere: Cmd+Shift+Space (Siri on macOS 27), Cmd+Space and
    /// Cmd+Option+Space (Spotlight), Ctrl+Space (ChatGPT), Option+Space (Claude's dictation).
    /// A new name each time the default changes, so an old stored default is not reused.
    static let togglePopup = Self("showOrionCmdOptO", initial: .init(.o, modifiers: [.command, .option]))
}

/// Owns the popup panel and the global hotkey that shows and hides it.
/// Lets the panel's own content hide the panel it lives in.
private final class Hider { var hide: (() -> Void)? }

final class PopupPresenter {
    private let store: ChatStore
    private let panel: FloatingPanel

    init(store: ChatStore, controller: ChatController, status: @escaping () -> String,
         openWindow: @escaping () -> Void = {}) {
        self.store = store
        let hider = Hider()
        panel = FloatingPanel {
            PopupView(store: store, chat: controller, status: status, voice: nil, openWindow: {
                hider.hide?()
                openWindow()
            })
        }
        hider.hide = { [weak panel] in panel?.orderOut(nil) }
        KeyboardShortcuts.onKeyUp(for: .togglePopup) { [weak self] in self?.toggle() }
    }

    func toggle() {
        if panel.isVisible { hide() } else { show() }
    }

    /// `chime: false` when the caller already chimed (the menu bar menu does on open).
    func show(chime: Bool = true) {
        store.prepareForShow(now: .now)
        position()
        panel.makeKeyAndOrderFront(nil)
        if chime { ActivationSound.shared.play() }
    }

    func hide() { panel.orderOut(nil) }

    var isVisible: Bool { panel.isVisible }
    var frame: NSRect { panel.frame }

    /// Top edge a fifth of the way down the screen with the mouse, centred horizontally.
    private func position() {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { panel.center(); return }
        let size = panel.frame.size
        let top = vf.maxY - vf.height * 0.2
        panel.setFrameOrigin(NSPoint(x: vf.midX - size.width / 2, y: top - size.height))
    }
}
