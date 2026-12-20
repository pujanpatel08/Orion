import Foundation
import Observation

/// The popup's transcript and input. Pure state: no I/O, so it is unit-tested directly.
@Observable
final class PopupModel {
    enum Role { case user, assistant }
    enum TurnState: Equatable { case streaming, done, error, cancelled }
    struct Turn: Identifiable, Equatable {
        let id: UUID
        let role: Role
        var text: String
        var state: TurnState
    }

    static let sessionIdle: TimeInterval = 900
    static let lostMessage = "Lost the brain mid-reply. Ask again in a few seconds."

    var input = ""
    /// Bumped on every show so the view re-focuses its text field.
    var focusTick = 0
    private(set) var turns: [Turn] = []
    private(set) var activeRequestId: String?
    private(set) var lastActivity: Date?

    func beginUserTurn(_ text: String, at: Date) {
        turns.append(Turn(id: UUID(), role: .user, text: text, state: .done))
        lastActivity = at
    }

    func attachRequest(_ id: String) { activeRequestId = id }

    func apply(_ n: BrainNotification, at: Date) {
        switch n {
        case .chatDelta(let rid, let text):
            guard rid == activeRequestId else { return }
            if let i = streamingIndex() { turns[i].text += text }
            else { turns.append(Turn(id: UUID(), role: .assistant, text: text, state: .streaming)) }
        case .chatDone(let rid, _):
            guard rid == activeRequestId else { return }
            if let i = streamingIndex() { turns[i].state = .done }
            activeRequestId = nil
        case .chatError(let rid, let message):
            guard rid == activeRequestId else { return }
            finishWithError(message)
        default:
            return
        }
        lastActivity = at
    }

    func showError(_ message: String, at: Date) {
        finishWithError(message)
        lastActivity = at
    }

    func markCancelled() {
        if let i = streamingIndex() { turns[i].state = .cancelled }
        activeRequestId = nil
    }

    func connectionLost(at: Date) {
        guard activeRequestId != nil else { return }
        finishWithError(Self.lostMessage)
        lastActivity = at
    }

    func prepareForShow(now: Date) {
        if activeRequestId == nil, let last = lastActivity, now.timeIntervalSince(last) >= Self.sessionIdle {
            turns.removeAll()
            lastActivity = nil
        }
        focusTick += 1
    }

    /// Ends the active reply as an error: a streaming turn keeps its partial text and gets the
    /// message appended after a space; with no reply yet, the message becomes its own turn.
    private func finishWithError(_ message: String) {
        if let i = streamingIndex() {
            turns[i].text += turns[i].text.isEmpty ? message : " " + message
            turns[i].state = .error
        } else {
            turns.append(Turn(id: UUID(), role: .assistant, text: message, state: .error))
        }
        activeRequestId = nil
    }

    private func streamingIndex() -> Int? {
        guard let last = turns.indices.last, turns[last].role == .assistant, turns[last].state == .streaming else { return nil }
        return last
    }
}
