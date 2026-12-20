import AppKit

/// The short chime played when the owner opens Orion (the menu bar menu now; the hotkey
/// popup from Task 24 calls `play()` too). Repeats within `minGap` are dropped so a menu
/// that opens submenus, or a double hotkey press, chimes once.
final class ActivationSound {
    /// Muted for now at the owner's request (2026-12-20). Set `enabled: true` to bring it back.
    static let shared = ActivationSound(enabled: false)

    /// When false, `play()` does nothing.
    let isEnabled: Bool

    private let sound: NSSound?
    private let minGap: TimeInterval
    private let now: () -> Date
    private var lastPlayed: Date?

    init(bundle: Bundle = .main, enabled: Bool = true, minGap: TimeInterval = 0.6, now: @escaping () -> Date = Date.init) {
        self.isEnabled = enabled
        self.minGap = minGap
        self.now = now
        if let url = bundle.url(forResource: "activate", withExtension: "wav"),
           let s = NSSound(contentsOf: url, byReference: true) {
            s.volume = 0.6
            sound = s
        } else {
            sound = nil
        }
    }

    var isLoaded: Bool { sound != nil }

    /// Returns true when the chime was started.
    @discardableResult
    func play() -> Bool {
        guard isEnabled else { return false }
        let t = now()
        if let last = lastPlayed, t.timeIntervalSince(last) < minGap { return false }
        lastPlayed = t
        guard let sound else { return false }
        sound.stop()
        return sound.play()
    }
}
