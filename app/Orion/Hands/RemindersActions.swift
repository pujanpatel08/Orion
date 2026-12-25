import Foundation

/// list_reminders and create_reminder. Titles come back as outside text; the brain wraps them.
final class RemindersActions: ActionRunner {
    let tools: Set<String> = ["list_reminders", "create_reminder"]
    let undoKinds: Set<UndoRecord.Kind> = [.deleteReminder]
    static let cap = 25

    private let store: any EventStoring
    init(store: any EventStoring) { self.store = store }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        try await EventAccess.ensure(store, .reminders)
        if req.tool == "list_reminders" {
            let named = req.args["list"]?.string
            let list = try (named?.isEmpty ?? true) ? nil : CalendarChoice.resolve(store.reminderLists(), named: named, noun: "list")
            let before = req.args["due_before"]?.string.flatMap(Validator.parseDate)
            let items = try await store.reminders(listId: list?.id, dueBefore: before).prefix(Self.cap).map { r -> JSONValue in
                var o: [String: JSONValue] = ["title": .string(r.title), "list": .string(r.list)]
                if let d = r.due { o["due"] = .string(EventAccess.iso(d)) }
                return .object(o)
            }
            return RunOutcome(result: .object(["reminders": .array(Array(items))]), undo: nil)
        }
        guard let title = req.args["title"]?.string else { throw ActionFailure(message: "failed") }
        let list = try CalendarChoice.resolve(store.reminderLists(), named: req.args["list"]?.string, noun: "list")
        let due = req.args["due"]?.string.flatMap(Validator.parseDate)
        let id: String
        do { id = try store.createReminder(title: title, due: due, listId: list.id, repeats: req.args["repeat"]?.string.flatMap(Repeat.init)) } catch { throw ActionFailure(message: "failed") }
        var result: [String: JSONValue] = ["created": .string(title), "list": .string(list.title)]
        if let due { result["due"] = .string(EventAccess.iso(due)) }
        let undo = UndoRecord(id: UUID().uuidString, summary: "Removed the reminder", kind: .deleteReminder,
                              payload: .object(["id": .string(id)]))
        return RunOutcome(result: .object(result), undo: undo)
    }

    func invert(_ record: UndoRecord) async throws {
        guard record.kind == .deleteReminder, let id = record.payload["id"]?.string else { throw ActionFailure(message: "failed") }
        do { try store.deleteReminder(id: id) } catch { throw ActionFailure(message: "failed") }
    }
}
