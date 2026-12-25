import EventKit
import Foundation

/// The real Reminders and Calendar through EventKit. Access is requested only on first use.
final class EventKitStore: EventStoring {
    private let store = EKEventStore()

    private func entity(_ e: EntityKind) -> EKEntityType { e == .reminders ? .reminder : .event }

    func access(_ e: EntityKind) async -> AccessState {
        switch EKEventStore.authorizationStatus(for: entity(e)) {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    func request(_ e: EntityKind) async -> Bool {
        do {
            return e == .reminders ? try await store.requestFullAccessToReminders() : try await store.requestFullAccessToEvents()
        } catch { return false }
    }

    private func ref(_ c: EKCalendar, default d: EKCalendar?) -> CalendarRef {
        CalendarRef(id: c.calendarIdentifier, title: c.title, account: c.source?.title ?? "", isDefault: c.calendarIdentifier == d?.calendarIdentifier)
    }
    func reminderLists() -> [CalendarRef] {
        let d = store.defaultCalendarForNewReminders()
        return store.calendars(for: .reminder).filter(\.allowsContentModifications).map { ref($0, default: d) }
    }
    func eventCalendars() -> [CalendarRef] {
        let d = store.defaultCalendarForNewEvents
        return store.calendars(for: .event).filter(\.allowsContentModifications).map { ref($0, default: d) }
    }

    func reminders(listId: String?, dueBefore: Date?) async throws -> [ReminderInfo] {
        var cals = store.calendars(for: .reminder)
        if let listId { cals = cals.filter { $0.calendarIdentifier == listId } }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: dueBefore, calendars: cals)
        // EventKit calls this back on its own queue: @Sendable keeps it off the main actor, so Swift 6's
        // isolation check doesn't trap there.
        return await withCheckedContinuation { cont in
            store.fetchReminders(matching: predicate) { @Sendable found in
                let out = (found ?? []).map { r in
                    ReminderInfo(title: r.title ?? "", due: r.dueDateComponents.flatMap { Calendar.current.date(from: $0) }, list: r.calendar.title)
                }
                cont.resume(returning: out)
            }
        }
    }

    func createReminder(title: String, due: Date?, listId: String, repeats: Repeat?) throws -> String {
        let r = EKReminder(eventStore: store)
        r.title = title
        guard let cal = store.calendar(withIdentifier: listId), cal.allowsContentModifications else { throw EventStoreError(message: "no list") }
        r.calendar = cal
        if let due {
            r.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: due)
            r.addAlarm(EKAlarm(absoluteDate: due))
        }
        if let repeats { r.addRecurrenceRule(repeats.rule) }
        try store.save(r, commit: true)
        return r.calendarItemIdentifier
    }

    func deleteReminder(id: String) throws {
        guard let r = store.calendarItem(withIdentifier: id) as? EKReminder else { throw EventStoreError(message: "gone") }
        try store.remove(r, commit: true)
    }

    func events(from: Date, to: Date) throws -> [EventInfo] {
        store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil))
            .sorted { $0.startDate < $1.startDate }
            .map { EventInfo(title: $0.title ?? "", start: $0.startDate, end: $0.endDate, calendar: $0.calendar.title, location: $0.location, allDay: $0.isAllDay) }
    }

    func createEvent(title: String, start: Date, end: Date, calendarId: String, location: String?, repeats: Repeat?) throws -> String {
        let e = EKEvent(eventStore: store)
        e.title = title
        e.startDate = start
        e.endDate = end
        e.location = location
        guard let cal = store.calendar(withIdentifier: calendarId), cal.allowsContentModifications else { throw EventStoreError(message: "no calendar") }
        e.calendar = cal
        if let repeats { e.addRecurrenceRule(repeats.rule) }
        try store.save(e, span: .thisEvent, commit: true)
        return e.eventIdentifier
    }

    func deleteEvent(id: String) throws {
        guard let e = store.event(withIdentifier: id) else { throw EventStoreError(message: "gone") }
        try store.remove(e, span: e.hasRecurrenceRules ? .futureEvents : .thisEvent, commit: true)  // undo takes back the whole series
    }
}
