import Foundation
import Testing
@testable import Orion

private final class SpeakerFakeTTS: TextToSpeech {
    private(set) var sentences: [String] = []
    func synthesize(_ sentence: String, voice: String) async throws -> [Float] {
        sentences.append(sentence)
        return [Float](repeating: 0.1, count: 240)
    }
}

/// `play` suspends until the test calls `release()`.
private final class SpeakerFakeOutput: AudioOutput {
    private(set) var plays = 0
    private(set) var stops = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func play(_ samples24k: [Float]) async {
        plays += 1
        await withCheckedContinuation { waiting.append($0) }
    }
    func stopNow() { stops += 1 }
    func release() {
        let w = waiting
        waiting = []
        w.forEach { $0.resume() }
    }
}

@MainActor
struct SpeakerTests {
    private func settle(_ until: () -> Bool = { false }) async {
        for _ in 0..<200 {
            if until() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func speaksInOrder() async {
        let tts = SpeakerFakeTTS(), out = SpeakerFakeOutput()
        let speaker = Speaker(tts: tts, output: out)
        speaker.enqueue("One.")
        speaker.enqueue("Two.")
        await settle { out.plays == 1 }
        #expect(speaker.isSpeaking)
        out.release()
        await settle { out.plays == 2 }
        out.release()
        await settle { !speaker.isSpeaking }
        #expect(tts.sentences == ["One.", "Two."])
        #expect(out.plays == 2)
        #expect(!speaker.isSpeaking)
    }

    @Test func stopDropsTheRest() async {
        let tts = SpeakerFakeTTS(), out = SpeakerFakeOutput()
        let speaker = Speaker(tts: tts, output: out)
        speaker.enqueue("One.")
        speaker.enqueue("Two.")
        speaker.enqueue("Three.")
        await settle { out.plays == 1 }
        speaker.stop()
        #expect(out.stops == 1)
        #expect(!speaker.isSpeaking)
        out.release()
        await settle()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(out.plays == 1)
        #expect(!speaker.isSpeaking)
    }

    @Test func enqueueAfterStopSpeaksAgain() async {
        let tts = SpeakerFakeTTS(), out = SpeakerFakeOutput()
        let speaker = Speaker(tts: tts, output: out)
        speaker.enqueue("One.")
        await settle { out.plays == 1 }
        speaker.stop()
        out.release()
        speaker.enqueue("Again.")
        await settle { out.plays == 2 }
        #expect(out.plays == 2)
        #expect(speaker.isSpeaking)
        out.release()
        await settle { !speaker.isSpeaking }
        #expect(tts.sentences.last == "Again.")
        #expect(!speaker.isSpeaking)
    }
}
