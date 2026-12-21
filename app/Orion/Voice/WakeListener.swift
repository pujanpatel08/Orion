import Foundation
import Observation

enum WakePause: String, Hashable { case pushToTalk, asleep, screenOff, locked, bluetoothInput, micDenied }
enum WakeState: Equatable { case off, paused, starting, listening, awaitingQuestion }
enum WakeEvent: Equatable { case command(String), bare, question(String), questionTimedOut }

/// Listens on the mic stream for "Hey Orion". Non-wake speech is counted and dropped: its text is
/// never stored, logged, shown or sent.
@Observable
final class WakeListener {
    private(set) var state: WakeState = .off
    private(set) var pauses: Set<WakePause> = []
    private(set) var note: String?
    private(set) var wakeCount = 0
    private(set) var discardedSegments = 0

    /// The instant is the end of speech: when `.speechEnd` arrived minus `WakeTuning.minSilence`.
    @ObservationIgnored var onWake: ((WakeEvent, ContinuousClock.Instant) async -> Void)?

    @ObservationIgnored private let mic: any StreamingAudioInput
    @ObservationIgnored private let models: VoiceModels
    @ObservationIgnored private let isSpeaking: () -> Bool
    @ObservationIgnored private let now: () -> ContinuousClock.Instant
    @ObservationIgnored private let sleep: (Duration) async -> Void

    @ObservationIgnored private var enabled = false
    @ObservationIgnored private var consumer: Task<Void, Never>?
    @ObservationIgnored private var buffer = ChunkBuffer()
    @ObservationIgnored private var collector = SegmentCollector()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var timerToken = 0
    @ObservationIgnored private var lastSpokeAt: ContinuousClock.Instant?
    @ObservationIgnored private var deafUntil: ContinuousClock.Instant?

    init(mic: any StreamingAudioInput, models: VoiceModels,
         isSpeaking: @escaping () -> Bool,
         now: @escaping () -> ContinuousClock.Instant = { .now },
         sleep: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.mic = mic
        self.models = models
        self.isSpeaking = isSpeaking
        self.now = now
        self.sleep = sleep
    }

    func setEnabled(_ on: Bool) async {
        enabled = on
        guard on else {
            apply()
            return
        }
        var permission = mic.permission
        if permission == .undetermined { permission = await mic.requestPermission() ? .granted : .denied }
        if permission == .denied {
            pauses.insert(.micDenied)
            note = VoiceController.denied
        } else {
            pauses.remove(.micDenied)
            if note == VoiceController.denied { note = nil }
        }
        guard enabled else { apply(); return }
        state = .starting
        await models.warm()
        await models.warmVad()
        apply()
    }

    func pause(_ r: WakePause) {
        pauses.insert(r)
        apply()
    }

    func resume(_ r: WakePause) {
        pauses.remove(r)
        apply()
    }

    func deafen(for d: Duration) {
        deafUntil = now() + d
    }

    func cancelQuestion() {
        guard state == .awaitingQuestion else { return }
        timerToken += 1
        state = .listening
    }

    // MARK: - Streaming

    private var shouldStream: Bool {
        enabled && pauses.isEmpty && models.stt != nil && models.vad != nil
    }

    private func apply() {
        if shouldStream {
            guard !mic.isStreaming else { return }
            do {
                let stream = try mic.startStream()
                note = note == VoiceController.micFailed ? nil : note
                state = .listening
                consumer = Task { [weak self] in
                    for await samples in stream {
                        guard let self, !Task.isCancelled else { return }
                        await self.consume(samples)
                    }
                }
            } catch {
                note = VoiceController.micFailed
                state = .paused
            }
        } else {
            if mic.isStreaming { mic.stopStream() }
            consumer?.cancel()
            consumer = nil
            buffer.reset()
            collector.reset()
            models.vad?.reset()
            generation += 1
            timerToken += 1
            if enabled, state == .starting, pauses.isEmpty { return }
            state = enabled ? .paused : .off
        }
    }

    private func consume(_ samples: [Float]) async {
        for chunk in buffer.add(samples) {
            guard !Task.isCancelled, let vad = models.vad else { return }
            let t = now()
            if isSpeaking() { lastSpokeAt = t }
            let deaf = isSpeaking()
                || lastSpokeAt.map { t < $0 + WakeTuning.speechTail } == true
                || deafUntil.map { t < $0 } == true
            if deaf {
                vad.reset()
                collector.reset()
                continue
            }
            let event = try? await vad.process(chunk)
            guard !Task.isCancelled else { return }
            if let segment = collector.add(chunk, event: event) {
                let endOfSpeech = now() - .seconds(WakeTuning.minSilence)
                transcribe(segment, endOfSpeech: endOfSpeech)
            }
        }
    }

    private func transcribe(_ segment: [Float], endOfSpeech: ContinuousClock.Instant) {
        guard let stt = models.stt else { return }
        let gen = generation
        Task { [weak self] in
            let text = try? await stt.transcribe(segment)
            guard let self, gen == self.generation, let text else { return }
            await self.handle(text, endOfSpeech: endOfSpeech)
        }
    }

    private func handle(_ text: String, endOfSpeech t0: ContinuousClock.Instant) async {
        switch state {
        case .listening:
            switch WakeRule.match(text) {
            case .none:
                discardedSegments += 1
            case .bare:
                wakeCount += 1
                state = .awaitingQuestion
                startQuestionTimer()
                await onWake?(.bare, t0)
            case .command(let c):
                wakeCount += 1
                await onWake?(.command(c), t0)
            }
        case .awaitingQuestion:
            timerToken += 1
            let c = TranscriptCleanup.clean(text)
            state = .listening
            await onWake?(c.isEmpty ? .questionTimedOut : .question(c), t0)
        default:
            break
        }
    }

    private func startQuestionTimer() {
        timerToken += 1
        let token = timerToken
        Task { [weak self] in
            guard let self else { return }
            await self.sleep(WakeTuning.questionWindow)
            guard token == self.timerToken, self.state == .awaitingQuestion, !self.collector.inSegment else { return }
            self.state = .listening
            await self.onWake?(.questionTimedOut, self.now())
        }
    }
}
