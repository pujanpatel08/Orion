import Foundation

nonisolated struct RestartPolicy {
    static let delays: [TimeInterval] = [0.5, 1, 2, 4, 8]
    static let stableUptime: TimeInterval = 60
    static let maxRestarts = 5
    static let window: TimeInterval = 120

    private var crashes: [Date] = []

    /// Delay before the next restart, or nil to give up.
    mutating func delayAfterCrash(at now: Date, uptime: TimeInterval) -> TimeInterval? {
        if uptime >= Self.stableUptime { crashes.removeAll() }
        crashes.removeAll { now.timeIntervalSince($0) > Self.window }
        crashes.append(now)
        guard crashes.count <= Self.maxRestarts else { return nil }
        return Self.delays[crashes.count - 1]
    }
}
