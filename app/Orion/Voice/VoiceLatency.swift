import Foundation
import Observation
import os

enum VoiceTurnKind: String { case pushToTalk, wake }

struct LatencySample: Equatable {
    let kind: VoiceTurnKind
    let transcriptMs: Int
    var firstAudioMs: Int?
}

/// Times each voice turn: end of speech to transcript, and end of speech to the first spoken audio.
/// It logs numbers only, never text.
@Observable
final class VoiceLatency {
    private(set) var last: LatencySample?

    @ObservationIgnored private let log: (LatencySample) -> Void
    @ObservationIgnored private var kind: VoiceTurnKind?
    @ObservationIgnored private var started: ContinuousClock.Instant?
    @ObservationIgnored private var transcriptAt: ContinuousClock.Instant?
    @ObservationIgnored private var pending: LatencySample?

    static let audioWindow: Duration = .seconds(30)

    init(log: @escaping (LatencySample) -> Void = VoiceLatency.systemLog) { self.log = log }

    func endOfSpeech(_ kind: VoiceTurnKind, at: ContinuousClock.Instant) {
        flushUnspoken()
        self.kind = kind
        started = at
        transcriptAt = nil
        pending = nil
        Self.signposter.emitEvent("EndOfSpeech")
    }

    func transcriptReady(at: ContinuousClock.Instant) {
        guard let kind, let started else { return }
        transcriptAt = at
        let sample = LatencySample(kind: kind, transcriptMs: Self.ms(at - started), firstAudioMs: nil)
        pending = sample
        last = sample
        Self.signposter.emitEvent("TranscriptReady")
    }

    func firstAudio(at: ContinuousClock.Instant) {
        guard var sample = pending, let started, let transcriptAt else { return }
        guard at - transcriptAt <= Self.audioWindow else { return }
        sample.firstAudioMs = Self.ms(at - started)
        last = sample
        clear()
        log(sample)
        Self.signposter.emitEvent("FirstAudio")
    }

    func abandon() {
        clear()
        last = nil
    }

    private func flushUnspoken() {
        if let sample = pending { log(sample) }
        clear()
    }

    private func clear() {
        kind = nil; started = nil; transcriptAt = nil; pending = nil
    }

    private static func ms(_ d: Duration) -> Int {
        let c = d.components
        return Int(c.seconds * 1000 + c.attoseconds / 1_000_000_000_000_000)
    }

    nonisolated private static let signposter = OSSignposter(subsystem: Bundle.main.bundleIdentifier ?? "orion", category: "latency")
    nonisolated private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "orion", category: "latency")

    nonisolated static func systemLog(_ s: LatencySample) {
        let f = s.firstAudioMs.map(String.init) ?? "none"
        logger.notice("voice turn kind=\(s.kind.rawValue, privacy: .public) transcript_ms=\(s.transcriptMs, privacy: .public) first_audio_ms=\(f, privacy: .public)")
    }
}
