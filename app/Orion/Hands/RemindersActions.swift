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
            let list = try checkedList(req.args["list"]?.string)
            let before = req.args["due_before"]?.string.flatMap(Validator.parseDate)
            let items = try await store.reminders(list: list, dueBefore: before).prefix(Self.cap).map { r -> JSONValue in
                var o: [String: JSONValue] = ["title": .string(r.title), "list": .string(r.list)]
                if let d = r.due { o["due"] = .string(EventAccess.iso(d)) }
                return .object(o)
            }
            return RunOutcome(result: .object(["reminders": .array(Array(items))]), undo: nil)
        }
        guard let title = req.args["title"]?.string else { throw ActionFailure(message: "failed") }
        let list = try checkedList(req.args["list"]?.string) ?? store.defaultReminderList()
        let due = req.args["due"]?.string.flatMap(Validator.parseDate)
        let id: String
        do { id = try store.createReminder(title: title, due: due, list: list) } catch { throw ActionFailure(message: "failed") }
        var result: [String: JSONValue] = ["created": .string(title), "list": .string(list)]
        if let due { result["due"] = .string(EventAccess.iso(due)) }
        let undo = UndoRecord(id: UUID().uuidString, summary: "Removed the reminder “\(title)”", kind: .deleteReminder,
                              payload: .object(["id": .string(id)]))
        return RunOutcome(result: .object(result), undo: undo)
    }

    private func checkedList(_ name: String?) throws -> String? {
        guard let name, !name.isEmpty else { return nil }
        guard let match = store.lists().first(where: { $0.lowercased() == name.lowercased() }) else {
            throw ActionFailure(message: "no such list", details: .object(["available": .array(store.lists().map { .string($0) })]))
        }
        return match
    }

    func invert(_ record: UndoRecord) async throws {
        guard record.kind == .deleteReminder, let id = record.payload["id"]?.string else { throw ActionFailure(message: "failed") }
        do { try store.deleteReminder(id: id) } catch { throw ActionFailure(message: "failed") }
    }
}
