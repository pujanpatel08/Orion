import Foundation

/// clipboard_read (text, capped) and clipboard_write (undo puts the old text back). The old text
/// lives in memory only: the undo journal never writes a clipboard record to disk.
final class ClipboardActions: ActionRunner {
    let tools: Set<String> = ["clipboard_read", "clipboard_write"]
    let undoKinds: Set<UndoRecord.Kind> = [.restoreClipboard]
    static let readCap = 4000

    private let board: any Pasteboard

    init(board: any Pasteboard) { self.board = board }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        if req.tool == "clipboard_read" {
            if board.isConcealed { throw ActionFailure(message: "clipboard is private") }
            let text = board.string() ?? ""
            return RunOutcome(result: .object(["text": .string(String(text.prefix(Self.readCap)))]), undo: nil)
        }
        // A password manager's copy is never kept, so there is nothing to undo to.
        let prev: String? = board.isConcealed ? nil : (board.string() ?? "")
        board.setString(req.args["text"]?.string ?? "")
        guard let prev else { return RunOutcome(result: .object(["copied": .bool(true)]), undo: nil) }
        let undo = UndoRecord(id: UUID().uuidString, summary: "Clipboard back to what it was", kind: .restoreClipboard,
                              payload: .object(["text": .string(prev)]))
        return RunOutcome(result: .object(["copied": .bool(true)]), undo: undo)
    }

    func invert(_ record: UndoRecord) async throws {
        guard record.kind == .restoreClipboard, let text = record.payload["text"]?.string else { throw ActionFailure(message: "failed") }
        board.setString(text)
    }
}
