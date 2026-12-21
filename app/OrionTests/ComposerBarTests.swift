import AppKit
import SwiftUI
import Testing
@testable import Orion

/// Hosts the composer in a real window and sends it key events in-process.
@Suite(.serialized) struct ComposerBarTests {
    private func host(_ store: ChatStore, _ brain: FakeBrain) async -> NSWindow {
        let chat = ChatController(brain: brain, store: store)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 120),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ComposerBar(store: store, chat: chat, voice: nil, compact: false))
        window.makeKeyAndOrderFront(nil)
        await settle()
        if !(window.firstResponder is NSTextView), let field = textField(in: window.contentView) {
            window.makeFirstResponder(field)   // the test host is not the active app
            await settle()
        }
        return window
    }

    private func textField(in view: NSView?) -> NSView? {
        guard let view else { return nil }
        if view is NSTextField || view is NSTextView { return view }
        return view.subviews.lazy.compactMap { textField(in: $0) }.first
    }

    private func settle() async {
        for _ in 0..<20 { try? await Task.sleep(for: .milliseconds(25)) }
    }

    private func press(_ window: NSWindow, shift: Bool) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: shift ? [.shift] : [],
                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil,
                                     characters: "\r", charactersIgnoringModifiers: "\r",
                                     isARepeat: false, keyCode: 36)!
            window.sendEvent(e)
        }
    }

    @Test func shiftReturnAddsALineAndReturnSends() async throws {
        let brain = FakeBrain(); brain.replies["chat.send"] = .success(#"{"request_id":"r1"}"#)
        let store = ChatStore(); store.input = "one"
        let window = await host(store, brain)
        defer { window.close() }
        try #require(window.firstResponder is NSTextView, "the field should take focus")
        press(window, shift: true)
        await settle()
        #expect(store.input == "one\n")
        #expect(brain.calls.isEmpty)
        press(window, shift: false)
        await settle()
        #expect(brain.calls.map(\.method) == ["chat.send"])
    }
}
