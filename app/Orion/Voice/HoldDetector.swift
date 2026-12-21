import Foundation

/// Tells a tap of the hotkey from a hold: more than 300 ms is a hold.
struct HoldDetector {
    static let threshold: Duration = .milliseconds(300)
    private var downAt: ContinuousClock.Instant?

    var isDown: Bool { downAt != nil }

    mutating func keyDown(at: ContinuousClock.Instant) {
        if downAt == nil { downAt = at }   // ignore key repeat
    }

    func isHold(at: ContinuousClock.Instant) -> Bool {
        guard let downAt else { return false }
        return downAt.duration(to: at) > Self.threshold
    }

    /// True when the press lasted more than the threshold.
    mutating func keyUp(at: ContinuousClock.Instant) -> Bool {
        defer { downAt = nil }
        return isHold(at: at)
    }
}
