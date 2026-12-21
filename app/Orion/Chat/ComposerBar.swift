import AppKit
import SwiftUI

/// The input row: a growing text field, Stop while a reply runs, and a mic button when voice exists.
struct ComposerBar: View {
    @Bindable var store: ChatStore
    let chat: ChatController
    let voice: VoiceController?
    let compact: Bool
    var trailing: AnyView? = nil
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            TextField("Ask Orion", text: $store.input, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: compact ? 22 : 15))
                .lineLimit(1...6)
                .focused($focused)
                .onSubmit { Task { await chat.submit() } }
                .onKeyPress(.return, phases: .down) { press in
                    // Return submits (onSubmit); Shift-Return adds a line at the cursor.
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    let inserted = NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                    if !inserted { store.input += "\n" }   // no key window to route through
                    return .handled
                }
            if store.activeRequestId != nil {
                Button("Stop") { Task { await chat.stop() } }
                    .controlSize(.small)
            }
            if voice != nil {
                Button {} label: { Image(systemName: "mic") }
                    .buttonStyle(.borderless)
                    .help("Hold to talk")
            }
            if let trailing { trailing }
        }
        .padding(.horizontal, compact ? 20 : 16)
        .padding(.vertical, compact ? 16 : 10)
        .frame(minHeight: compact ? 64 : 0)
        .onAppear { focused = true }
        .onChange(of: store.focusTick) { focused = true }
    }
}
