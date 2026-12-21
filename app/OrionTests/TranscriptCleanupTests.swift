import Foundation
import Testing
@testable import Orion

struct TranscriptCleanupTests {
    @Test func heyRyanBecomesHeyOrion() {
        #expect(TranscriptCleanup.clean("Hey Ryan, pause the music.") == "Hey Orion, pause the music.")
    }
    @Test func okRyanKeepsGreeting() {
        #expect(TranscriptCleanup.clean("ok ryan set a timer") == "ok Orion set a timer")
        #expect(TranscriptCleanup.clean("hi ryan what time is it") == "hi Orion what time is it")
        #expect(TranscriptCleanup.clean("hello there ryan") == "hello there Orion")
    }
    @Test func periodAfterGreeting() {
        #expect(TranscriptCleanup.clean("Hey. Ryan, pause the music") == "Hey. Orion, pause the music")
    }
    @Test func leadingRyan() {
        #expect(TranscriptCleanup.clean("Ryan, what's next") == "Orion, what's next")
    }
    @Test func midSentenceRyanUnchanged() {
        #expect(TranscriptCleanup.clean("call Ryan later") == "call Ryan later")
    }
    @Test func ryanairUnchanged() {
        #expect(TranscriptCleanup.clean("Ryanair flights") == "Ryanair flights")
    }
    @Test func noLettersGivesEmpty() {
        #expect(TranscriptCleanup.clean("  ...  ") == "")
    }
    @Test func resampleSameLengthAt48k() {
        let out = TranscriptCleanup.resampleTo16k([Float](repeating: 0.1, count: 48_000), from: 48_000)
        #expect(out.count == 16_000)
    }
}
