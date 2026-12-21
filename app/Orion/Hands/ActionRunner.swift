import Foundation

nonisolated struct UndoRecord: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case deleteReminder, deleteEvent, restoreClipboard, restoreVolume, cancelTimer }
    let id: String
    let summary: String
    let kind: Kind
    let payload: JSONValue
}

struct RunOutcome: Sendable {
    var result: JSONValue
    var undo: UndoRecord?
}

/// Does one group of actions. Runners are the only code that touches macOS; the executor
/// decides whether they get to run.
protocol ActionRunner: AnyObject {
    var tools: Set<String> { get }
    func run(_ req: ActionRequest) async throws -> RunOutcome
    /// The undo kinds this runner can reverse.
    var undoKinds: Set<UndoRecord.Kind> { get }
    func invert(_ record: UndoRecord) async throws
}

extension ActionRunner {
    var undoKinds: Set<UndoRecord.Kind> { [] }
    func invert(_ record: UndoRecord) async throws {}
}
