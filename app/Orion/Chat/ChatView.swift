import SwiftUI

/// The chat window's content: past conversations on the left, the open one on the right.
struct ChatView: View {
    let store: ChatStore
    let chat: ChatController
    let voice: VoiceController?

    var body: some View {
        NavigationSplitView {
            ConversationList(store: store, chat: chat)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            VStack(spacing: 0) {
                TranscriptView(store: store, status: nil)
                if let confirm = chat.confirm, confirm.pending != nil || confirm.notice != nil {
                    Divider()
                    ConfirmCard(confirm: confirm).padding(12)
                }
                Divider()
                ComposerBar(store: store, chat: chat, voice: voice, compact: false)
            }
        }
        .onChange(of: store.activeRequestId) { old, new in
            if old != nil, new == nil { Task { await chat.refreshConversations() } }
        }
    }
}
