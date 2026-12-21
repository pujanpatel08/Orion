import SwiftUI

struct PopupView: View {
    let store: ChatStore
    let chat: ChatController
    let status: () -> String
    let voice: VoiceController?
    let openWindow: () -> Void
    @State private var transcriptHeight: CGFloat = 0
    @State private var composerHeight: CGFloat = Self.inputHeight

    static let maxHeight: CGFloat = 480
    private static let inputHeight: CGFloat = 64

    var body: some View {
        let statusText = status()
        let shownStatus: String? = statusText.hasPrefix("Qwen ready") ? nil : statusText
        VStack(alignment: .leading, spacing: 0) {
            ComposerBar(store: store, chat: chat, voice: voice, compact: true, trailing: AnyView(
                Button(action: openWindow) { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.borderless)
                    .help("Open in chat window")
            ))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
            if shownStatus != nil || !store.turns.isEmpty {
                Divider()
                // As tall as the bubbles, up to what the composer leaves of the 480 pt.
                TranscriptView(store: store, status: shownStatus) { transcriptHeight = $0 }
                    .frame(height: min(transcriptHeight, Self.maxHeight - composerHeight - 1))
            }
        }
        .frame(width: 560)
        .frame(maxHeight: Self.maxHeight)
        .background(.thickMaterial)   // the panel itself is clear; never show the window behind
    }
}
