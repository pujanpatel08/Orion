import Foundation

/// The "Listen for Hey Orion" switch. Off until the owner turns it on.
enum WakeSetting {
    static let key = "listenForWake"
    static func isOn(_ d: UserDefaults = .standard) -> Bool { d.bool(forKey: key) }
}
