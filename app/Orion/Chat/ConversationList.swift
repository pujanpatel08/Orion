import SwiftUI

/// The chat window's sidebar: past conversations grouped by day.
struct ConversationList: View {
    let store: ChatStore
    let chat: ChatController

    typealias Section = (title: String, items: [ConversationSummary])

    var body: some View {
        let selection = Binding<String?>(
            get: { store.sessionId },
            set: { if let id = $0, id != store.sessionId { Task { await chat.open(id) } } })
        Group {
            if store.conversations.isEmpty {
                Text("No conversations yet").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: selection) {
                    ForEach(Self.sections(store.conversations, now: .now, calendar: .current), id: \.title) { section in
                        SwiftUI.Section(section.title) {
                            ForEach(section.items) { Text($0.title).lineLimit(1).tag($0.id) }
                        }
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button { Task { await chat.newConversation() } } label: { Image(systemName: "square.and.pencil") }
                    .help("New chat")
            }
        }
    }

    static func sections(_ items: [ConversationSummary], now: Date, calendar: Calendar) -> [Section] {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let startToday = calendar.startOfDay(for: now)
        var buckets: [[ConversationSummary]] = [[], [], [], []]
        for item in items {
            let date = f.date(from: item.lastActivityAt) ?? plain.date(from: item.lastActivityAt) ?? .distantPast
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: startToday).day ?? Int.max
            let i = days <= 0 ? 0 : days == 1 ? 1 : days <= 7 ? 2 : 3
            buckets[i].append(item)
        }
        let titles = ["Today", "Yesterday", "Previous 7 days", "Older"]
        return zip(titles, buckets).filter { !$0.1.isEmpty }.map { (title: $0.0, items: $0.1) }
    }
}
