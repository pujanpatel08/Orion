import Foundation

/// list_events (at most 31 days, 25 events, no notes) and create_event (no invitees).
final class CalendarActions: ActionRunner {
    let tools: Set<String> = ["list_events", "create_event"]
    let undoKinds: Set<UndoRecord.Kind> = [.deleteEvent]
    static let cap = 25

    private let store: any EventStoring
    init(store: any EventStoring) { self.store = store }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        if req.tool == "list_events" {
            guard let s = req.args["start"]?.string.flatMap(Validator.parseDate), let e = req.args["end"]?.string.flatMap(Validator.parseDate),
                  e > s, e.timeIntervalSince(s) <= 31 * 86400 else { throw ActionFailure(message: "range is at most 31 days") }
            try await EventAccess.ensure(store, .events)
            let items: [JSONValue]
            do {
                items = try store.events(from: s, to: e).prefix(Self.cap).map { ev in
                    var o: [String: JSONValue] = ["title": .string(ev.title), "start": .string(EventAccess.iso(ev.start)),
                                                  "end": .string(EventAccess.iso(ev.end)), "calendar": .string(ev.calendar)]
                    if let l = ev.location, !l.isEmpty { o["location"] = .string(l) }
                    return .object(o)
                }
            } catch { throw ActionFailure(message: "failed") }
            return RunOutcome(result: .object(["events": .array(items)]), undo: nil)
        }
        try await EventAccess.ensure(store, .events)
        guard let title = req.args["title"]?.string, let start = req.args["start"]?.string.flatMap(Validator.parseDate) else {
            throw ActionFailure(message: "failed")
        }
        var calendar = store.defaultCalendar()
        if let name = req.args["calendar"]?.string, !name.isEmpty {
            guard let match = store.calendars().first(where: { $0.lowercased() == name.lowercased() }) else {
                throw ActionFailure(message: "no such calendar", details: .object(["available": .array(store.calendars().map { .string($0) })]))
            }
            calendar = match
        }
        var end = start.addingTimeInterval(3600)
        if let e = req.args["end"]?.string.flatMap(Validator.parseDate) { end = e }
        else if case .number(let m)? = req.args["duration_minutes"] { end = start.addingTimeInterval(m * 60) }
        let location = req.args["location"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let id: String
        do { id = try store.createEvent(title: title, start: start, end: end, calendar: calendar, location: location) }
        catch { throw ActionFailure(message: "failed") }
        let result: JSONValue = .object(["created": .string(title), "start": .string(EventAccess.iso(start)),
                                         "end": .string(EventAccess.iso(end)), "calendar": .string(calendar)])
        let undo = UndoRecord(id: UUID().uuidString, summary: "Removed the event “\(title)”", kind: .deleteEvent,
                              payload: .object(["id": .string(id)]))
        return RunOutcome(result: result, undo: undo)
    }

    func invert(_ record: UndoRecord) async throws {
        guard record.kind == .deleteEvent, let id = record.payload["id"]?.string else { throw ActionFailure(message: "failed") }
        do { try store.deleteEvent(id: id) } catch { throw ActionFailure(message: "failed") }
    }
}
