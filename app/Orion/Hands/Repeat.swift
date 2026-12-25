import EventKit
import Foundation

/// How often a reminder or event comes back: the rule names the brain sends, and nothing else.
nonisolated enum Repeat: Equatable, Sendable {
    case daily, weekly, biweekly, monthly, yearly
    case on([Int])  // weekdays, 1 = Sunday as in Calendar

    private static let days = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    init?(_ s: String) {
        switch s {
        case "daily": self = .daily
        case "weekly": self = .weekly
        case "biweekly": self = .biweekly
        case "monthly": self = .monthly
        case "yearly": self = .yearly
        case "weekdays": self = .on([2, 3, 4, 5, 6])
        case "weekends": self = .on([1, 7])
        default:
            let found = s.split(separator: ",", omittingEmptySubsequences: false).map { Self.days.firstIndex(of: String($0)) }
            guard (1...7).contains(found.count), !found.contains(nil) else { return nil }
            self = .on(found.compactMap { $0.map { $0 + 1 } })
        }
    }

    var rule: EKRecurrenceRule {
        switch self {
        case .daily: EKRecurrenceRule(recurrenceWith: .daily, interval: 1, end: nil)
        case .weekly: EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: nil)
        case .biweekly: EKRecurrenceRule(recurrenceWith: .weekly, interval: 2, end: nil)
        case .monthly: EKRecurrenceRule(recurrenceWith: .monthly, interval: 1, end: nil)
        case .yearly: EKRecurrenceRule(recurrenceWith: .yearly, interval: 1, end: nil)
        case .on(let days):
            EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, daysOfTheWeek: days.compactMap { EKWeekday(rawValue: $0).map { EKRecurrenceDayOfWeek($0) } },
                             daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil, end: nil)
        }
    }
}
