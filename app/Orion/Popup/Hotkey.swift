import AppKit
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    /// Cmd+Option+O. Taken elsewhere: Cmd+Shift+Space (Siri on macOS 27), Cmd+Space and
    /// Cmd+Option+Space (Spotlight), Ctrl+Space (ChatGPT), Option+Space (Claude's dictation).
    /// A new name each time the default changes, so an old stored default is not reused.
    static let togglePopup = Self("showOrionCmdOptO", initial: .init(.o, modifiers: [.command, .option]))
}

/// Lets the panel's own content hide the panel it lives in.
private final class Hider { var hide: (() -> Void)? }

/// Owns the popup panel and the global hotkey that shows and hides it.
final class PopupPresenter {
    private let store: ChatStore
    private let panel: FloatingPanel
    private let voice: VoiceController?
    private var hold = HoldDetector()
    private var holdTask: Task<Void, Never>?
    private var listeningBegan = false
    private let onAppear: () -> Void
    private let onWanted: () -> Void

    init(store: ChatStore, controller: ChatController, status: @escaping () -> String,
         voice: VoiceController? = nil, openWindow: @escaping () -> Void = {}, onAppear: @escaping () -> Void = {},
         onWanted: @escaping () -> Void = {}) {
        self.store = store
        self.onWanted = onWanted
        self.onAppear = onAppear
        self.voice = voice
        let hider = Hider()
        panel = FloatingPanel {
            PopupView(store: store, chat: controller, status: status, voice: voice, openWindow: {
                hider.hide?()
                openWindow()
            })
        }
        hider.hide = { [weak panel] in panel?.orderOut(nil) }
        panel.onBecameKey = { [onAppear] in onAppear() }
        KeyboardShortcuts.onKeyDown(for: .togglePopup) { [weak self] in self?.keyDown() }
        KeyboardShortcuts.onKeyUp(for: .togglePopup) { [weak self] in self?.keyUp() }
    }

    /// A press longer than 300 ms is push-to-talk; a shorter one toggles the popup on release.
    private func keyDown() {
        guard let voice else { return }
        guard !hold.isDown else { return }
        onWanted()
        hold.keyDown(at: .now)
        holdTask = Task { [weak self] in
            try? await Task.sleep(for: HoldDetector.threshold)
            guard let self, !Task.isCancelled, self.hold.isDown else { return }
            self.listeningBegan = true
            if !self.panel.isVisible { self.show(chime: false) }
            await voice.begin()
        }
    }

    private func keyUp() {
        guard let voice else { toggle(); return }
        _ = hold.keyUp(at: .now)
        holdTask?.cancel()
        holdTask = nil
        if listeningBegan {
            // The popup stays open, with the note if there is one; never also toggle.
            listeningBegan = false
            Task { await voice.end() }
        } else {
            toggle()
        }
    }

    func toggle() {
        if panel.isVisible { hide() } else { show() }
    }

    /// `chime: false` when the caller already chimed (the menu bar menu does on open).
    func show(chime: Bool = true) {
        onWanted()
        store.prepareForShow(now: .now)
        position()
        panel.makeKeyAndOrderFront(nil)
        onAppear()
        if chime { ActivationSound.shared.play() }
    }

    /// A wake opens the popup with the chime, or leaves an open one alone.
    func showForWake() {
        if !panel.isVisible { show(chime: true) } else { onWanted() }
    }

    /// A finished timer shows the popup without taking focus or typing, and leaves an open one alone.
    func showForTimer() {
        guard !panel.isVisible else { return }
        position()
        panel.showWithoutFocus()
        onAppear()
    }

    func hide() { panel.orderOut(nil) }

    var isVisible: Bool { panel.isVisible }
    var isKey: Bool { panel.isKeyWindow }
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
