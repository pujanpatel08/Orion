import Foundation

/// The voices Orion can speak with (Phonon 31m voices).
enum VoiceChoice {
    static let key = "voice"
    static let fallback = "en_gb_Hugh"
    static let all: [(id: String, name: String)] = [("en_gb_Hugh", "Hugh"), ("en_gb_Edwin", "Edwin"), ("en_gb_Alfie", "Alfie")]

    static func current(_ d: UserDefaults = .standard) -> String {
        guard let v = d.string(forKey: key), all.contains(where: { $0.id == v }) else { return fallback }
        return v
    }
}
