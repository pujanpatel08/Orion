import Foundation
import Observation

enum ConfirmOutcome: Equatable { case confirmed, declined, timedOut, cancelled }

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

/// Holds the one action card waiting for an answer. The executor awaits `ask`. The card's buttons
/// call `click` (any turn). A spoken yes or no goes through `answer`, which only counts for a card
/// that came from a push-to-talk turn: a wake or typed turn can never confirm by voice.
@Observable
final class ConfirmationCenter {
    static let leftIt = "Left it."

    private(set) var pending: ActionRequest?
    private(set) var pendingOrigin: ChatStore.TurnOrigin?
    /// A short line the card area shows after a card times out.
    private(set) var notice: String?
    @ObservationIgnored private var waiter: CheckedContinuation<ConfirmOutcome, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var noticeTimer: Task<Void, Never>?
    @ObservationIgnored private let timeout: Duration
    @ObservationIgnored private let speak: (String) -> Void
    @ObservationIgnored private let sleep: (Duration) async throws -> Void
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var shownAt = Date.distantPast
    /// A Run click this soon after the card appears is ignored (a stray key press or click).
    static let runDelay: TimeInterval = 0.5

    init(speak: @escaping (String) -> Void = { _ in }, timeout: Duration = .seconds(60),
         sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         now: @escaping () -> Date = Date.init) {
        self.speak = speak
        self.timeout = timeout
        self.sleep = sleep
        self.now = now
    }

    func ask(_ r: ActionRequest, origin: ChatStore.TurnOrigin) async -> ConfirmOutcome {
        finish(.cancelled)
        notice = nil
        pending = r
        pendingOrigin = origin
        shownAt = now()
        if origin == .pushToTalk { speak("Want me to \(r.summary.lowercasedFirst)? Hold the key and say yes or no.") }
        return await withCheckedContinuation { cont in
            waiter = cont
            timer = Task { [weak self, timeout, sleep] in
                try? await sleep(timeout)
                guard !Task.isCancelled else { return }
                self?.timeOut()
            }
        }
    }

    func click(_ yn: YesNo) { finish(yn == .yes ? .confirmed : .declined) }

    /// The panel just appeared or became key: the Run delay starts over, so a card that comes back into
    /// view is never answered by a stray key press or click.
    func panelAppeared() { if pending != nil { shownAt = now() } }

    /// The Run button. Ignored for half a second after the card appears.
    @discardableResult
    func clickRun() -> Bool {
        guard pending != nil, now().timeIntervalSince(shownAt) >= Self.runDelay else { return false }
        finish(.confirmed)
        return true
    }

    /// A spoken answer. Returns whether it was taken: only for the push-to-talk card the owner
    /// saw when they started speaking (`callId`), and still showing.
    @discardableResult
    func answer(_ yn: YesNo, callId: String?) -> Bool {
        guard let pending, pending.callId == callId, pendingOrigin == .pushToTalk else { return false }
        finish(yn == .yes ? .confirmed : .declined)
        return true
    }

    /// Drops the card for this call, if it is the one showing.
    func cancel(callId: String) { if pending?.callId == callId { finish(.cancelled) } }

    func cancelAll() { finish(.cancelled) }

    /// Shows a short line in the card area (a finished timer), unless a card is waiting.
    func announce(_ line: String, for duration: Duration = .seconds(8)) {
        guard pending == nil else { return }
        notice = line
        noticeTimer?.cancel()
        noticeTimer = Task { [weak self, sleep] in
            try? await sleep(duration)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    private func timeOut() {
        guard pending != nil else { return }
        let origin = pendingOrigin
        finish(.timedOut)
        notice = Self.leftIt
        if origin == .pushToTalk { speak(Self.leftIt) }
        noticeTimer?.cancel()
        noticeTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    private func finish(_ outcome: ConfirmOutcome) {
        timer?.cancel(); timer = nil
        let w = waiter
        waiter = nil
        pending = nil
        pendingOrigin = nil
        w?.resume(returning: outcome)
    }
}
