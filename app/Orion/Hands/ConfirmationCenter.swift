import Foundation
import Observation

enum ConfirmOutcome: Equatable { case confirmed, declined, timedOut, cancelled }
enum YesNo { case yes, no }

/// Holds the one action card waiting for an answer. The executor awaits `ask`; the card's buttons
/// call `click`. Spoken answers, the card view and the origin rules arrive with Task 6.
@Observable
final class ConfirmationCenter {
    private(set) var pending: ActionRequest?
    private(set) var pendingOrigin: ChatStore.TurnOrigin?
    @ObservationIgnored private var waiter: CheckedContinuation<ConfirmOutcome, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private let timeout: Duration
    @ObservationIgnored private let speak: (String) -> Void

    init(speak: @escaping (String) -> Void = { _ in }, timeout: Duration = .seconds(60)) {
        self.speak = speak
        self.timeout = timeout
    }

    func ask(_ r: ActionRequest, origin: ChatStore.TurnOrigin) async -> ConfirmOutcome {
        finish(.cancelled)
        pending = r
        pendingOrigin = origin
        return await withCheckedContinuation { cont in
            waiter = cont
            timer = Task { [weak self, timeout] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                self?.finish(.timedOut)
            }
        }
    }

    func click(_ yn: YesNo) { finish(yn == .yes ? .confirmed : .declined) }

    /// Drops the card for this call, if it is the one showing.
    func cancel(callId: String) { if pending?.callId == callId { finish(.cancelled) } }

    func cancelAll() { finish(.cancelled) }

    private func finish(_ outcome: ConfirmOutcome) {
        timer?.cancel(); timer = nil
        let w = waiter
        waiter = nil
        pending = nil
        pendingOrigin = nil
        w?.resume(returning: outcome)
    }
}
