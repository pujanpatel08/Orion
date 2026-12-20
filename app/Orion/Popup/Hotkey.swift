import AppKit
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    /// Option+Space: macOS 27 takes Cmd+Shift+Space for Siri, Spotlight owns Cmd+Space and
    /// Cmd+Option+Space, and ChatGPT uses Ctrl+Space. (A new name, so the old default is not reused.)
    static let togglePopup = Self("showOrion", initial: .init(.space, modifiers: [.option]))
}

/// Owns the popup panel and the global hotkey that shows and hides it.
final class PopupPresenter {
    private let model: PopupModel
    private let panel: FloatingPanel

    init(model: PopupModel, controller: ChatController, status: @escaping () -> String) {
        self.model = model
        panel = FloatingPanel { PopupView(model: model, chat: controller, status: status) }
        KeyboardShortcuts.onKeyUp(for: .togglePopup) { [weak self] in self?.toggle() }
    }

    func toggle() {
        if panel.isVisible { hide() } else { show() }
    }

    /// `chime: false` when the caller already chimed (the menu bar menu does on open).
    func show(chime: Bool = true) {
        model.prepareForShow(now: .now)
        position()
        panel.makeKeyAndOrderFront(nil)
        if chime { ActivationSound.shared.play() }
    }

    func hide() { panel.orderOut(nil) }

    /// Top edge a fifth of the way down the screen with the mouse, centred horizontally.
    private func position() {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { panel.center(); return }
        let size = panel.frame.size
        let top = vf.maxY - vf.height * 0.2
        panel.setFrameOrigin(NSPoint(x: vf.midX - size.width / 2, y: top - size.height))
    }
}
