import AppKit
import SwiftUI

/// Non-activating floating panel that can still become key (so a TextField takes typing)
/// without activating Orion or stealing the frontmost app. Esc or a click elsewhere hides it.
final class FloatingPanel: NSPanel {
    init<Content: View>(@ViewBuilder content: () -> Content) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 560, height: 64),
                   styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false            // app is never active; don't auto-hide on that
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        let host = NSHostingController(rootView: content())
        host.sizingOptions = [.preferredContentSize]   // the panel follows the view's height
        contentViewController = host
    }

    /// Called whenever the panel becomes key (it reappears for typing).
    var onBecameKey: (() -> Void)?

    override func becomeKey() {
        super.becomeKey()
        onBecameKey?()
    }

    /// Shows the panel without taking keyboard focus, for something that happens on its own (a timer).
    func showWithoutFocus() { orderFrontRegardless() }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {       // click elsewhere -> hide
        super.resignKey()
        orderOut(nil)
    }

    override func cancelOperation(_ sender: Any?) { orderOut(nil) }   // Esc

    /// Grow and shrink downward from a fixed top edge, like Spotlight.
    override func setContentSize(_ size: NSSize) {
        let top = frame.maxY
        super.setContentSize(size)
        var f = frame
        f.origin.y = top - f.height
        setFrameOrigin(f.origin)
    }

    /// Orion has no Edit menu, so the text-editing shortcuts are sent here; every other
    /// Command key is swallowed so Cmd+Q/W/H never reach Orion's own menu (quitting would
    /// unload the 7 GB model). Cmd+W, Cmd+Q and Cmd+H just hide the panel.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard mods.contains(.command) else { return super.performKeyEquivalent(with: event) }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let action: Selector?
        switch (key, mods.contains(.shift)) {
        case ("a", false): action = #selector(NSResponder.selectAll(_:))
        case ("c", false): action = #selector(NSText.copy(_:))
        case ("v", false): action = #selector(NSText.paste(_:))
        case ("x", false): action = #selector(NSText.cut(_:))
        case ("z", false): action = Selector(("undo:"))
        case ("z", true): action = Selector(("redo:"))
        case ("\r", _): return super.performKeyEquivalent(with: event)  // Run on the action card
        case ("w", _), ("q", _), ("h", _): orderOut(nil); return true
        default: action = nil
        }
        if let action { NSApp.sendAction(action, to: nil, from: self) }
        return true
    }
}
