import SwiftUI

struct PopupView: View {
    let store: ChatStore
    let chat: ChatController
    let status: () -> String
    let voice: VoiceController?
    let openWindow: () -> Void
    @State private var transcriptHeight: CGFloat = 0
    @State private var composerHeight: CGFloat = Self.inputHeight
    @State private var cardHeight: CGFloat = 0

    static let maxHeight: CGFloat = 480
    private static let inputHeight: CGFloat = 64

    var body: some View {
        let statusText = status()
        let shownStatus: String? = statusText.hasPrefix("Qwen ready") || statusText == AppStatus.resting ? nil : statusText
        let confirm = chat.confirm
        let cardShown = confirm.map { $0.pending != nil || $0.notice != nil } ?? false
        let used = composerHeight + (cardShown ? cardHeight + 1 : 0)
        VStack(alignment: .leading, spacing: 0) {
            ComposerBar(store: store, chat: chat, voice: voice, compact: true, trailing: AnyView(
                Button(action: openWindow) { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.borderless)
                    .help("Open in chat window")
            ))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
            if let confirm, cardShown {
                Divider()
                ConfirmCard(confirm: confirm)
                    .padding(12)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
            }
            if shownStatus != nil || !store.turns.isEmpty {
                Divider()
                // As tall as the bubbles, up to what the composer leaves of the 480 pt.
                TranscriptView(store: store, status: shownStatus) { transcriptHeight = $0 }
                    .frame(height: min(transcriptHeight, max(0, Self.maxHeight - used - 1)))
            }
        }
        .frame(width: 560)
        .frame(maxHeight: Self.maxHeight)
        .background(.thickMaterial)   // the panel itself is clear; never show the window behind
    }
}
