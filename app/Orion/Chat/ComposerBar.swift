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
        VStack(alignment: .leading, spacing: 4) {
            row
            if let voice, let note = voice.note {
                HStack(spacing: 8) {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                    if voice.state == .unavailable {
                        Button("Open Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, compact ? 20 : 16)
                .padding(.bottom, 8)
            }
        }
    }

    private var row: some View {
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
            if let voice { MicButton(voice: voice) }
            if let trailing { trailing }
        }
        .padding(.horizontal, compact ? 20 : 16)
        .padding(.vertical, compact ? 16 : 10)
        .frame(minHeight: compact ? 64 : 0)
        .onAppear { focused = true }
        .onChange(of: store.focusTick) { focused = true }
    }
}

/// Press and hold to talk: red pulsing ring while listening, a spinner while transcribing.
private struct MicButton: View {
    let voice: VoiceController
    @State private var pressing = false
    @State private var pulse = false

    private var isListening: Bool { voice.state == .listening || voice.state == .wakeListening }

    var body: some View {
        ZStack {
            if voice.state == .transcribing {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: isListening ? "mic.fill" : "mic")
                    .foregroundStyle(isListening ? Color.red : Color.primary)
            }
            if isListening {
                Circle().stroke(Color.red, lineWidth: 2)
                    .frame(width: 26, height: 26)
                    .scaleEffect(pulse ? 1.25 : 0.9)
                    .opacity(pulse ? 0.2 : 0.9)
                    .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: pulse)
                    .onAppear { pulse = true }
                    .onDisappear { pulse = false }
            }
        }
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !pressing else { return }
                pressing = true
                Task { await voice.begin() }
            }
            .onEnded { _ in
                pressing = false
                Task { await voice.end() }
            })
        .help("Hold to talk")
    }
}
