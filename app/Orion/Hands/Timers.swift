import Foundation
import Observation

/// set_timer, list_timers, cancel_timer. Timers live in memory (a restart drops them) and use
/// Task.sleep. When one is done, `onDone` gets the sentence to say.
@Observable
final class Timers: ActionRunner {
    struct Item: Identifiable, Equatable {
        let id: String
        let label: String
        let seconds: Int
        let fireAt: Date
    }

    let tools: Set<String> = ["set_timer", "list_timers", "cancel_timer"]
    let undoKinds: Set<UndoRecord.Kind> = [.cancelTimer]
    static let maxTimers = 20

    private(set) var items: [Item] = []
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let sleep: (Duration) async throws -> Void
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored var onDone: (String) -> Void

    init(sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         now: @escaping () -> Date = Date.init, onDone: @escaping (String) -> Void = { _ in }) {
        self.sleep = sleep
        self.now = now
        self.onDone = onDone
    }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        switch req.tool {
        case "set_timer":
            guard case .number(let n)? = req.args["seconds"] else { throw ActionFailure(message: "failed") }
            guard items.count < Self.maxTimers else { throw ActionFailure(message: "too many timers") }
            let item = start(seconds: Int(n), label: req.args["label"]?.string ?? "")
            let undo = UndoRecord(id: UUID().uuidString, summary: "Cancel the \(Self.describe(item.seconds)) timer", kind: .cancelTimer,
                                  payload: .object(["id": .string(item.id)]))
            return RunOutcome(result: .object(["id": .string(item.id), "seconds": .number(Double(item.seconds))]), undo: undo)
        case "list_timers":
            let list = items.sorted { $0.fireAt < $1.fireAt }.map { i -> JSONValue in
                .object(["id": .string(i.id), "label": .string(i.label),
                         "remaining_seconds": .number(max(1, i.fireAt.timeIntervalSince(now()).rounded(.up)))])
            }
            return RunOutcome(result: .object(["timers": .array(list)]), undo: nil)
        default:
            let id = req.args["id"]?.string
            guard let item = id.flatMap({ id in items.first { $0.id == id } }) ?? (id == nil ? items.last : nil) else {
                throw ActionFailure(message: "no such timer")
            }
            cancel(item.id)
            return RunOutcome(result: .object(["cancelled": .string(item.label.isEmpty ? Self.describe(item.seconds) : item.label)]), undo: nil)
        }
    }

    func invert(_ record: UndoRecord) async throws {
        guard record.kind == .cancelTimer, let id = record.payload["id"]?.string else { throw ActionFailure(message: "failed") }
        cancel(id)
    }

    @discardableResult
    func start(seconds: Int, label: String) -> Item {
        let item = Item(id: String(UUID().uuidString.prefix(8)), label: label, seconds: seconds,
                        fireAt: now().addingTimeInterval(Double(seconds)))
        items.append(item)
        tasks[item.id] = Task { [weak self, sleep] in
            try? await sleep(.seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.fire(item.id)
        }
        return item
    }

    func cancel(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        items.removeAll { $0.id == id }
    }

    private func fire(_ id: String) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        tasks[id] = nil
        items.removeAll { $0.id == id }
        let what = item.label.isEmpty ? Self.describe(item.seconds) : item.label
        onDone("Your \(what) timer is done.")
    }

    /// "5-minute", "2-hour", "30-second".
    static func describe(_ seconds: Int) -> String {
        if seconds % 3600 == 0 { return "\(seconds / 3600)-hour" }
        if seconds % 60 == 0 { return "\(seconds / 60)-minute" }
        return "\(seconds)-second"
    }
}
