import SwiftUI

/// The bubbles of the open conversation, newest at the bottom.
struct TranscriptView: View {
    let store: ChatStore
    let status: String?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                if let status {
                    Text(status).font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(store.turns) { turn in
                    MessageBubble(turn: turn)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .defaultScrollAnchor(.bottom)
    }
}
