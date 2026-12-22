import Foundation

nonisolated enum EntityKind: Sendable { case reminders, events }
nonisolated enum AccessState: Sendable { case granted, denied, notDetermined }

nonisolated struct ReminderInfo: Equatable, Sendable {
    let title: String
    let due: Date?
    let list: String
}

nonisolated struct EventInfo: Equatable, Sendable {
    let title: String
    let start: Date
    let end: Date
    let calendar: String
    let location: String?
}

nonisolated struct EventStoreError: Error, Equatable, Sendable { let message: String }

/// Reminders and Calendar behind one seam. The real one is EventKit; tests and Debug builds use
/// FakeEventStore, so development never pops a permission prompt.
protocol EventStoring: AnyObject {
    func access(_ e: EntityKind) async -> AccessState
    func request(_ e: EntityKind) async -> Bool
    func reminders(list: String?, dueBefore: Date?) async throws -> [ReminderInfo]
    func createReminder(title: String, due: Date?, list: String?) throws -> String
    func deleteReminder(id: String) throws
    func events(from: Date, to: Date) throws -> [EventInfo]
    func createEvent(title: String, start: Date, end: Date, calendar: String?, location: String?) throws -> String
    func deleteEvent(id: String) throws
    func defaultReminderList() -> String
    func defaultCalendar() -> String
    func lists() -> [String]
    func calendars() -> [String]
}

/// Shared by the two runners: ask for access only when it has never been decided.
enum EventAccess {
    static func ensure(_ store: any EventStoring, _ kind: EntityKind) async throws {
        let name = kind == .reminders ? "Reminders" : "Calendar"
        switch await store.access(kind) {
        case .granted: return
        case .notDetermined:
            if await store.request(kind) { return }
        case .denied: break
        }
        throw ActionFailure(message: "Orion isn't allowed to use \(name). Allow it in Privacy & Security → \(name).")
    }

    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        return f.string(from: d)
    }
}

/// In-memory store for tests and Debug builds.
final class FakeEventStore: EventStoring {
    struct Stored { var id: String; var info: EventInfo; var notes: String = ""; var hasAttendees = false }
    struct StoredReminder { var id: String; var title: String; var due: Date?; var list: String }

    var reminderAccess: AccessState = .granted
    var eventAccess: AccessState = .granted
    var grantOnRequest = true
    private(set) var requests: [EntityKind] = []
    private(set) var eventQueries = 0
    var events: [Stored] = []
    var storedReminders: [StoredReminder] = []
    var reminders: [ReminderInfo] { storedReminders.map { ReminderInfo(title: $0.title, due: $0.due, list: $0.list) } }

    func access(_ e: EntityKind) async -> AccessState { e == .reminders ? reminderAccess : eventAccess }

    func request(_ e: EntityKind) async -> Bool {
        requests.append(e)
        let state: AccessState = grantOnRequest ? .granted : .denied
        if e == .reminders { reminderAccess = state } else { eventAccess = state }
        return grantOnRequest
    }

    func defaultReminderList() -> String { "Reminders" }
    func defaultCalendar() -> String { "Home" }
    func lists() -> [String] { ["Reminders", "Errands"] }
    func calendars() -> [String] { ["Home", "Work"] }

    func reminders(list: String?, dueBefore: Date?) async throws -> [ReminderInfo] {
        reminders.filter { r in
            (list == nil || r.list.lowercased() == list!.lowercased()) && (dueBefore == nil || r.due.map { $0 <= dueBefore! } ?? false)
        }
    }

    func createReminder(title: String, due: Date?, list: String?) throws -> String {
        let id = UUID().uuidString
        storedReminders.append(StoredReminder(id: id, title: title, due: due, list: list ?? defaultReminderList()))
        return id
    }

    func deleteReminder(id: String) throws {
        guard storedReminders.contains(where: { $0.id == id }) else { throw EventStoreError(message: "gone") }
        storedReminders.removeAll { $0.id == id }
    }

    func events(from: Date, to: Date) throws -> [EventInfo] {
        eventQueries += 1
        return events.map(\.info).filter { $0.start < to && $0.end > from }.sorted { $0.start < $1.start }
    }

    func createEvent(title: String, start: Date, end: Date, calendar: String?, location: String?) throws -> String {
        let id = UUID().uuidString
        events.append(Stored(id: id, info: EventInfo(title: title, start: start, end: end, calendar: calendar ?? defaultCalendar(), location: location)))
        return id
    }

    func deleteEvent(id: String) throws {
        guard events.contains(where: { $0.id == id }) else { throw EventStoreError(message: "gone") }
        events.removeAll { $0.id == id }
    }

    /// Two made-up events tomorrow, for live checks.
    static func seeded(now: Date = Date()) -> FakeEventStore {
        let s = FakeEventStore()
        let cal = Calendar.current
        let day = cal.startOfDay(for: cal.date(byAdding: .day, value: 1, to: now)!)
        func at(_ h: Int, _ m: Int = 0) -> Date { cal.date(bySettingHour: h, minute: m, second: 0, of: day)! }
        s.events = [
            Stored(id: "seed1", info: EventInfo(title: "Planning sync", start: at(10), end: at(10, 30), calendar: "Work", location: nil)),
            Stored(id: "seed2", info: EventInfo(title: "Piano lesson", start: at(16), end: at(17), calendar: "Home", location: "Studio")),
        ]
        return s
    }
}
