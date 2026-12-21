import Foundation
import Testing
@testable import Orion

struct VoiceSettingsTests {
    private func freshDefaults() -> UserDefaults {
        let name = "orion.test.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func defaultVoiceIsHugh() {
        #expect(VoiceChoice.current(freshDefaults()) == "en_gb_Hugh")
    }

    @Test func unknownStoredVoiceFallsBackToHugh() {
        let d = freshDefaults()
        d.set("en_us_Nobody", forKey: VoiceChoice.key)
        #expect(VoiceChoice.current(d) == "en_gb_Hugh")
        d.set("en_gb_Edwin", forKey: VoiceChoice.key)
        #expect(VoiceChoice.current(d) == "en_gb_Edwin")
    }

    @Test func speakRepliesDefaultsToVoiceTurns() {
        #expect(SpeakReplies.current(freshDefaults()) == .voiceTurns)
    }
}
