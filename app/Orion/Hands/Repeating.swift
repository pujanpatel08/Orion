import Foundation

/// "Every three hours, remind me to drink water." The Reminders app can't repeat by the hour, so Orion keeps
/// these itself, on disk. They speak only while Orion runs; after a sleep, one that was missed speaks once.
final class Repeating: ActionRunner {
    struct Item: Codable, Equatable {
        let id: String
        let text: String
        let minutes: Int
        var next: Date
    }

    let tools: Set<String> = ["repeat_reminder", "list_repeating", "stop_repeating"]
    let undoKinds: Set<UndoRecord.Kind> = [.stopRepeating]
    static let limit = 20

    private(set) var items: [Item]
    private let file: URL
    private let isBusy: () -> Bool
    private let now: () -> Date
    private let calendar: Calendar
    private let alert: (HeadsUp.Alert) -> Void
    private var loop: Task<Void, Never>?

    init(file: URL, isBusy: @escaping () -> Bool = { false }, now: @escaping () -> Date = Date.init,
         calendar: Calendar = .current, alert: @escaping (HeadsUp.Alert) -> Void) {
        self.file = file
        self.isBusy = isBusy
        self.now = now
        self.calendar = calendar
        self.alert = alert
        items = (try? JSONDecoder().decode([Item].self, from: Data(contentsOf: file))) ?? []
    }

    func start() {
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.check()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    func check() {
        let t = now()
        let due = items.filter { $0.next <= t }
        guard !due.isEmpty, !isBusy() else { return }
        for i in items.indices where items[i].next <= t {
            let step = Double(items[i].minutes) * 60
            items[i].next += (floor(t.timeIntervalSince(items[i].next) / step) + 1) * step
        }
        try? save(items)
        let line = "Reminder: " + due.map { CardRows.escape($0.text) }.joined(separator: ". And ") + "."
        alert(.init(line: line, aloud: (8..<23).contains(calendar.component(.hour, from: t))))
    }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        switch req.tool {
        case "repeat_reminder":
            guard case .number(let n)? = req.args["minutes"], n >= 5, let text = req.args["text"]?.string else { throw ActionFailure(message: "failed") }
            // Saying it again changes the rhythm instead of adding a second one.
            var list = items.filter { $0.text.caseInsensitiveCompare(text) != .orderedSame }
            guard list.count < Self.limit else { throw ActionFailure(message: "too many reminders") }
            let item = Item(id: String(UUID().uuidString.prefix(8)), text: text, minutes: Int(n), next: now().addingTimeInterval(n * 60))
            list.append(item)
            try save(list)
            return RunOutcome(result: .object(["id": .string(item.id)]),
                              undo: UndoRecord(id: UUID().uuidString, summary: "Stop the repeating reminder", kind: .stopRepeating,
                                               payload: .object(["id": .string(item.id)])))
        case "list_repeating":
            return RunOutcome(result: .object(["reminders": .array(items.map {
                .object(["id": .string($0.id), "text": .string($0.text), "minutes": .number(Double($0.minutes))])
            })]), undo: nil)
        default:
            let id = req.args["id"]?.string
            guard let id, items.contains(where: { $0.id == id }) else { throw ActionFailure(message: "no such reminder") }
            try save(items.filter { $0.id != id })
            return RunOutcome(result: .object([:]), undo: nil)
        }
    }

    func invert(_ record: UndoRecord) async throws {
        guard record.kind == .stopRepeating, let id = record.payload["id"]?.string else { throw ActionFailure(message: "failed") }
        try save(items.filter { $0.id != id })
    }

    private func save(_ list: [Item]) throws {
        try JSONEncoder().encode(list).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        items = list
    }
}
