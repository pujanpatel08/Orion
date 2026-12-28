import AppKit
import SwiftUI

/// The chat window: a normal titled window (Orion shows in the Dock while it is open).
final class ChatWindow {
    private let store: ChatStore
    private let chat: ChatController
    private let voice: VoiceController?
    private let onWanted: () -> Void
    private var window: NSWindow?

    init(store: ChatStore, chat: ChatController, voice: VoiceController? = nil, onWanted: @escaping () -> Void = {}) {
        self.store = store
        self.onWanted = onWanted
        self.chat = chat
        self.voice = voice
    }

    var isOpen: Bool { window?.isVisible ?? false }

    func show() {
        onWanted()
        NSApp.activate()
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: ChatView(store: store, chat: chat, voice: voice)))
            w.title = "Orion"
            w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 820, height: 600))
            w.contentMinSize = NSSize(width: 560, height: 400)
            if !w.setFrameUsingName("OrionChat") { w.center() }
            w.setFrameAutosaveName("OrionChat")
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        store.prepareForShow(now: .now)
        DockPresence.shared.update()
        Task { await chat.refreshConversations() }
    }

    func close() { window?.close() }
}
