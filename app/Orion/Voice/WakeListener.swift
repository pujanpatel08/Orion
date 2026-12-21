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
    @ObservationIgnored private var warming = false
    /// Finished segments whose transcript has not been handled yet.
    @ObservationIgnored private var pendingSegments = 0
    /// The last segment's transcription; the next one waits for it.
    @ObservationIgnored private var lastTranscription: Task<Void, Never>?

    static let notReady = "Orion couldn't load wake listening. Turn it off and on to try again."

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
        // Already listening (a second "on"): leave the state alone, or it would stick at .starting.
        if !mic.isStreaming { state = .starting }
        warming = true
        await models.warm()
        await models.warmVad()
        warming = false
        if models.stt == nil || models.vad == nil {
            note = Self.notReady
        } else if note == Self.notReady {
            note = nil
        }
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
            if enabled, warming, state == .starting, pauses.isEmpty { return }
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
        // One segment at a time, in order: a question must not overtake the "Hey Orion" before it.
        // Only a Void task is kept; the text stays a local and is never stored.
        let previous = lastTranscription
        pendingSegments += 1
        lastTranscription = Task { [weak self] in
            await previous?.value
            let text = try? await stt.transcribe(segment)
            guard let self else { return }
            self.pendingSegments -= 1
            guard gen == self.generation, let text, let event = self.handle(text) else { return }
            // Not awaited here, so a slow reply never holds up the next segment.
            Task { await self.onWake?(event, endOfSpeech) }
        }
    }

    private func handle(_ text: String) -> WakeEvent? {
        switch state {
        case .listening:
            switch WakeRule.match(text) {
            case .none:
                discardedSegments += 1
                return nil
            case .bare:
                wakeCount += 1
                state = .awaitingQuestion
                startQuestionTimer()
                return .bare
            case .command(let c):
                wakeCount += 1
                return .command(c)
            }
        case .awaitingQuestion:
            timerToken += 1
            let c = TranscriptCleanup.clean(text)
            state = .listening
            return c.isEmpty ? .questionTimedOut : .question(c)
        default:
            return nil
        }
    }

    private func startQuestionTimer() {
        timerToken += 1
        let token = timerToken
        Task { [weak self] in
            guard let self else { return }
            await self.sleep(WakeTuning.questionWindow)
            // A segment that started in time is waited for, through its transcription.
            while token == self.timerToken, self.state == .awaitingQuestion,
                  self.collector.inSegment || self.pendingSegments > 0 {
                await self.sleep(.milliseconds(100))
            }
            guard token == self.timerToken, self.state == .awaitingQuestion else { return }
            self.state = .listening
            await self.onWake?(.questionTimedOut, self.now())
        }
    }
}
