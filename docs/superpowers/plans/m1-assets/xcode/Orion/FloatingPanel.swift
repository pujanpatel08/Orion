import AppKit
import SwiftUI

/// Non-activating floating panel that can still become key (so a TextField takes typing)
/// without activating Orion or stealing the frontmost app.
public final class FloatingPanel: NSPanel {
    public init<Content: View>(@ViewBuilder content: () -> Content) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 560, height: 120),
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
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        contentView = NSHostingView(rootView: content())
        center()
    }
    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }
    public override func resignKey() {       // click elsewhere -> hide
        super.resignKey()
        orderOut(nil)
    }
    public override func cancelOperation(_ sender: Any?) { orderOut(nil) }   // Esc
}

public final class PopupModel: ObservableObject {
    @Published public var text = ""
    @Published public var focusTick = 0
    public init() {}
}

public struct PopupView: View {
    @ObservedObject var model: PopupModel
    @FocusState private var focused: Bool
    public init(model: PopupModel) { self.model = model }
    public var body: some View {
        TextField("Ask Orion", text: $model.text)
            .textFieldStyle(.plain)
            .font(.system(size: 22))
            .padding(20)
            .focused($focused)
            .onChange(of: model.focusTick) { focused = true }
            .onAppear { focused = true }
    }
}
