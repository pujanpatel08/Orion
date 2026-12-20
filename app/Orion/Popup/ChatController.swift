import Foundation
import Observation

/// Sends the popup's input to the brain and feeds its chat notifications into the model.
@Observable
final class ChatController {
    static let unreachable = "Can't reach the brain. It should be back in a few seconds."

    @ObservationIgnored private let brain: any BrainRPC
    let model: PopupModel
    @ObservationIgnored private let now: () -> Date

    init(brain: any BrainRPC, model: PopupModel, now: @escaping () -> Date = Date.init) {
        self.brain = brain
        self.model = model
        self.now = now
    }

    func submit() async {
        let text = model.input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        await cancelActive()
        model.beginUserTurn(text, at: now())
        model.input = ""
        do {
            let r = try await brain.call("chat.send", ChatSendParams(text: text), as: ChatSendResult.self)
            model.attachRequest(r.requestId)
        } catch BrainClientError.rpc(_, let message) {
            model.showError(message, at: now())
        } catch {
            model.showError(Self.unreachable, at: now())
        }
    }

    func stop() async { await cancelActive() }

    func handle(_ n: BrainNotification) { model.apply(n, at: now()) }

    /// Cancels the running reply (best effort: a dead socket still ends it locally).
    private func cancelActive() async {
        guard let rid = model.activeRequestId else { return }
        model.markCancelled()
        _ = try? await brain.call("chat.cancel", ChatCancelParams(requestId: rid), as: OkResult.self)
    }
}
