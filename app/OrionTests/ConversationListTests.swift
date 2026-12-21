import Testing
import Foundation
@testable import Orion

@Suite struct ConversationListTests {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ id: String, daysAgo: Int) -> ConversationSummary {
        let d = cal.date(byAdding: .day, value: -daysAgo, to: now)!
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let s = f.string(from: d)
        return ConversationSummary(id: id, startedAt: s, lastActivityAt: s, title: id)
    }

    @Test func groupsByDay() {
        let s = ConversationList.sections([item("a", daysAgo: 0), item("b", daysAgo: 1), item("c", daysAgo: 3), item("d", daysAgo: 30)],
                                          now: now, calendar: cal)
        #expect(s.map(\.title) == ["Today", "Yesterday", "Previous 7 days", "Older"])
        #expect(s.allSatisfy { $0.items.count == 1 })
        let only = ConversationList.sections([item("a", daysAgo: 0), item("b", daysAgo: 0)], now: now, calendar: cal)
        #expect(only.map(\.title) == ["Today"])
    }
}
