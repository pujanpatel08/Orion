import Testing
import Foundation
@testable import Orion

@Suite struct ActivationSoundTests {
    @Test func chimeShipsInTheApp() {
        #expect(ActivationSound(bundle: Bundle(for: AppDelegate.self)).isLoaded)
    }

    @Test func repeatsWithinTheGapAreDropped() {
        var clock = Date(timeIntervalSince1970: 0)
        let s = ActivationSound(bundle: Bundle(for: AppDelegate.self), minGap: 0.6, now: { clock })
        let first = s.play()
        clock += 0.3
        #expect(s.play() == false)
        clock += 0.5
        #expect(s.play() == first)
    }

    @Test func mutedChimeNeverPlays() {
        let s = ActivationSound(bundle: Bundle(for: AppDelegate.self), enabled: false)
        #expect(s.isLoaded)
        #expect(s.play() == false)
    }

    @Test func sharedChimeIsMuted() {
        #expect(ActivationSound.shared.isEnabled == false)
    }
}
