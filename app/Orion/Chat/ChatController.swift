import Foundation
import Observation

/// Sends the popup's input to the brain and feeds its chat notifications into the store.
@Observable
final class ChatController {
    static let goneMessage = "That conversation is gone."
    static let unreachable = "Can't reach the brain. It should be back in a few seconds."

    @ObservationIgnored private let brain: any BrainRPC
    let store: ChatStore
    @ObservationIgnored private let now: () -> Date

    init(brain: any BrainRPC, store: ChatStore, now: @escaping () -> Date = Date.init) {
        self.brain = brain
        self.store = store
        self.now = now
    }

    func submit(origin: ChatStore.TurnOrigin = .typed) async {
        let text = store.input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        await cancelActive()
        store.beginUserTurn(text, at: now(), origin: origin)
        store.input = ""
        do {
            let r = try await brain.call("chat.send", ChatSendParams(text: text, sessionId: store.sessionId), as: ChatSendResult.self)
            store.attachRequest(r.requestId)
        } catch BrainClientError.rpc(_, let message) {
            if message == Self.goneMessage { store.forgetSession() }
            store.showError(message, at: now())
        } catch {
            store.showError(Self.unreachable, at: now())
        }
    }

    func stop() async { await cancelActive() }

    func handle(_ n: BrainNotification) { store.apply(n, at: now()) }

    func refreshConversations() async {
        if let r = try? await brain.call("chat.sessions.list", SessionsListParams(limit: 50), as: SessionsListResult.self) {
            store.conversations = r.sessions
            if store.sessionId == nil, !store.turns.isEmpty, let first = r.sessions.first { store.adopt(first.id) }
        }
    }

    func open(_ id: String) async {
        await cancelActive()
        do {
            let r = try await brain.call("chat.session.get", SessionGetParams(id: id), as: SessionGetResult.self)
            store.load(r.id, messages: r.messages)
        } catch BrainClientError.rpc(_, let message) {
            // The open conversation is untouched, so keep sending to it.
            store.showError(message, at: now())
        } catch {
            store.showError(Self.unreachable, at: now())
        }
    }

    func newConversation() async {
        await cancelActive()
        do {
            let r = try await brain.call("chat.session.new", EmptyParams(), as: SessionNewResult.self)
            store.startNew(id: r.id)
        } catch BrainClientError.rpc(_, let message) {
            store.showError(message, at: now())
        } catch {
            store.showError(Self.unreachable, at: now())
        }
    }

    /// Cancels the running reply (best effort: a dead socket still ends it locally).
    private func cancelActive() async {
        guard let rid = store.activeRequestId else { return }
        store.markCancelled()
        _ = try? await brain.call("chat.cancel", ChatCancelParams(requestId: rid), as: OkResult.self)
    }
}
