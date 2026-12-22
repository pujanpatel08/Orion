import Foundation

/// The pieces of the action system the app delegate and the debug probe share.
struct Hands {
    static let pausedKey = "actionsPaused"
    let executor: Executor
    let confirm: ConfirmationCenter
    let audit: AuditLog
    let undo: UndoJournal
    var fakeEvents: FakeEventStore? = nil
    var fakeMedia: FakeMediaScripter? = nil
}
