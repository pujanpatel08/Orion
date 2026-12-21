import Foundation
import Testing
@testable import Orion

@MainActor
struct VoiceLatencyTests {
    private final class Sink { var samples: [LatencySample] = [] }

    private func rig() -> (VoiceLatency, Sink) {
        let sink = Sink()
        return (VoiceLatency(log: { sink.samples.append($0) }), sink)
    }

    @Test func recordsBothIntervals() {
        let (l, sink) = rig()
        let t = ContinuousClock.now
        l.endOfSpeech(.pushToTalk, at: t)
        l.transcriptReady(at: t + .milliseconds(40))
        l.firstAudio(at: t + .milliseconds(780))
        #expect(l.last == LatencySample(kind: .pushToTalk, transcriptMs: 40, firstAudioMs: 780))
        #expect(sink.samples.count == 1)
    }

    @Test func secondAudioIsIgnored() {
        let (l, sink) = rig()
        let t = ContinuousClock.now
        l.endOfSpeech(.wake, at: t)
        l.transcriptReady(at: t + .milliseconds(40))
        l.firstAudio(at: t + .milliseconds(780))
        l.firstAudio(at: t + .milliseconds(900))
        #expect(sink.samples.count == 1)
        #expect(l.last?.firstAudioMs == 780)
    }

    @Test func newTurnLogsAnUnspokenOne() {
        let (l, sink) = rig()
        let t = ContinuousClock.now
        l.endOfSpeech(.pushToTalk, at: t)
        l.transcriptReady(at: t + .milliseconds(40))
        l.endOfSpeech(.wake, at: t + .seconds(5))
        #expect(sink.samples == [LatencySample(kind: .pushToTalk, transcriptMs: 40, firstAudioMs: nil)])
    }

    @Test func abandonedTurnIsNotRecorded() {
        let (l, sink) = rig()
        let t = ContinuousClock.now
        l.endOfSpeech(.pushToTalk, at: t)
        l.abandon()
        l.firstAudio(at: t + .milliseconds(500))
        #expect(l.last == nil)
        #expect(sink.samples.isEmpty)
    }

    @Test func audioAfterThirtySecondsIsIgnored() {
        let (l, sink) = rig()
        let t = ContinuousClock.now
        l.endOfSpeech(.pushToTalk, at: t)
        l.transcriptReady(at: t + .milliseconds(40))
        l.firstAudio(at: t + .seconds(31))
        #expect(l.last?.firstAudioMs == nil)
        #expect(sink.samples.isEmpty)
    }
}
