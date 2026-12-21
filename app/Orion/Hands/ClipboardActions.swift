import Foundation

/// clipboard_read (text, capped) and clipboard_write (undo puts the old text back).
final class ClipboardActions: ActionRunner {
    let tools: Set<String> = ["clipboard_read", "clipboard_write"]
    let undoKinds: Set<UndoRecord.Kind> = [.restoreClipboard]
    static let readCap = 4000

    private let board: any Pasteboard

    init(board: any Pasteboard) { self.board = board }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        if req.tool == "clipboard_read" {
            let text = board.string() ?? ""
            return RunOutcome(result: .object(["text": .string(String(text.prefix(Self.readCap)))]), undo: nil)
        }
        let prev = board.string() ?? ""
        board.setString(req.args["text"]?.string ?? "")
        let undo = UndoRecord(id: UUID().uuidString, summary: "Clipboard back to what it was", kind: .restoreClipboard,
                              payload: .object(["text": .string(prev)]))
        return RunOutcome(result: .object(["copied": .bool(true)]), undo: undo)
    }

    func invert(_ record: UndoRecord) async throws {
        guard record.kind == .restoreClipboard, let text = record.payload["text"]?.string else { throw ActionFailure(message: "failed") }
        board.setString(text)
    }
}
