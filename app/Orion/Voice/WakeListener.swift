import Foundation
import Observation

enum WakePause: String, Hashable { case pushToTalk, asleep, screenOff, locked, bluetoothInput, micDenied }
enum WakeState: Equatable { case off, paused, starting, listening, awaitingQuestion }
/// `heard`: Orion's name was said and the speaker is still talking; only a hint to open the popup.
enum WakeEvent: Equatable { case heard, command(String), bare, question(String), questionTimedOut }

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
    /// A question must START by this instant; speech that starts later is never sent as a question.
    @ObservationIgnored private var questionDeadline: ContinuousClock.Instant?
    @ObservationIgnored private var lastSpokeAt: ContinuousClock.Instant?
    @ObservationIgnored private var warming = false
    /// What was just said, until enough silence shows the speaker is done.
    private struct Held {
        let audio: [Float]
        let startedAt: ContinuousClock.Instant
        let endOfSpeech: ContinuousClock.Instant
        var gap: [[Float]] = []
        var quiet = 0
        var verdict: Verdict?
    }
    /// `text` is nil for speech that was not for Orion. `quiet`: silent chunks to wait for.
    private struct Verdict { let text: String?; let quiet: Int }
    @ObservationIgnored private var held: Held?
    @ObservationIgnored private var heldToken = 0
    @ObservationIgnored private var heardSegment = 0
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

    /// Orion just asked something: the next speech is the answer, with no "Hey Orion" needed.
    /// Returns whether it is listening for it.
    func listenForAnswer() -> Bool {
        guard state == .listening else { return false }
        state = .awaitingQuestion
        startQuestionTimer()
        return true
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
                let gen = generation
                consumer = Task { [weak self] in
                    for await samples in stream {
                        guard let self, !Task.isCancelled else { return }
                        await self.consume(samples)
                    }
                    // The mic ended the stream itself (device gone, engine failed to restart):
                    // say so instead of claiming to listen on a dead mic.
                    guard let self, !Task.isCancelled, gen == self.generation else { return }
                    self.generation += 1
                    self.timerToken += 1
                    self.questionDeadline = nil
                    self.buffer.reset()
                    self.collector.reset()
                    self.held = nil
                    self.models.vad?.reset()
                    self.note = VoiceController.micFailed
                    self.state = .paused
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
            held = nil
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
            let deaf = isSpeaking() || lastSpokeAt.map { t < $0 + WakeTuning.speechTail } == true
            if deaf {
                vad.reset()
                collector.reset()
                // Nothing more can join what was already said, so it is not waited on.
                held?.quiet = WakeTuning.unfinishedHold
                commitIfReady()
                continue
            }
            let event = try? await vad.process(chunk)
            guard !Task.isCancelled else { return }
            if let segment = collector.add(chunk, event: event) {
                hold(segment)
            } else if collector.inSegment {
                checkForName()
            } else if held != nil {
                held?.gap.append(chunk)
                held?.quiet += 1
                commitIfReady()
            }
        }
    }

    /// Speech paused. It is transcribed at once, and acted on only after a short silence: speech that
    /// starts again first is joined on, so "open Chrome and... go to YouTube" stays one request.
    private func hold(_ segment: [Float]) {
        guard let stt = models.stt else { return }
        let end = now() - .seconds(WakeTuning.minSilence)
        var audio = segment
        var startedAt = end - .seconds(Double(segment.count) / 16_000)
        if let h = held, h.audio.count + h.gap.count * WakeTuning.chunk + segment.count > WakeTuning.maxSegmentSamples {
            // Too long to join: act on what was said so far, and take the rest as new speech.
            held?.quiet = WakeTuning.unfinishedHold
            commitIfReady()
        } else if let h = held {
            // The new segment already carries the last quiet chunk as its pre-roll.
            audio = h.audio + h.gap.dropLast(WakeTuning.preRollChunks).flatMap { $0 } + segment
            startedAt = h.startedAt
        }
        heldToken += 1
        let token = heldToken, gen = generation
        held = Held(audio: audio, startedAt: startedAt, endOfSpeech: end)
        let previous = lastTranscription
        lastTranscription = Task { [weak self] in
            await previous?.value
            guard let self, gen == self.generation, token == self.heldToken else { return }
            let text = (try? await stt.transcribe(audio)) ?? ""
            guard gen == self.generation, token == self.heldToken, self.held != nil else { return }
            self.held?.verdict = self.verdict(text, full: audio.count >= WakeTuning.maxSegmentSamples)
            self.commitIfReady()
        }
    }

    private func verdict(_ text: String, full: Bool) -> Verdict {
        if state == .listening {
            switch WakeRule.match(text) {
            // Not for Orion: the text is dropped here, never kept.
            case .none: return Verdict(text: nil, quiet: full ? 0 : WakeTuning.finishedHold)
            case .bare: return Verdict(text: text, quiet: 0)
            case .command: break
            }
        }
        let quiet = WakeRule.soundsUnfinished(text) ? WakeTuning.unfinishedHold : WakeTuning.finishedHold
        return Verdict(text: text, quiet: full ? 0 : quiet)
    }

    private func commitIfReady() {
        guard let h = held, let v = h.verdict, !collector.inSegment, h.quiet >= v.quiet else { return }
        held = nil
        guard let text = v.text else { discardedSegments += 1; return }
        guard let event = handle(text, startedAt: h.startedAt) else { return }
        // Not awaited here, so a slow reply never holds up the next segment.
        Task { await onWake?(event, h.endOfSpeech) }
    }

    /// While someone is still talking: has Orion's name been said yet? Lets the popup open mid-sentence.
    private func checkForName() {
        guard state == .listening, held == nil, let stt = models.stt,
              WakeTuning.nameCheckChunks.contains(collector.current.count / WakeTuning.chunk) else { return }
        let audio = collector.current, gen = generation, segment = collector.segmentId
        let previous = lastTranscription
        lastTranscription = Task { [weak self] in
            await previous?.value
            guard let self, self.heardSegment != segment, self.collector.segmentId == segment, self.collector.inSegment else { return }
            let text = (try? await stt.transcribe(audio)) ?? ""
            guard gen == self.generation, self.state == .listening, self.collector.inSegment,
                  self.collector.segmentId == segment, WakeRule.namedEarly(text) else { return }
            self.heardSegment = segment
            Task { await self.onWake?(.heard, self.now()) }
        }
    }

    private func handle(_ text: String, startedAt: ContinuousClock.Instant) -> WakeEvent? {
        if state == .awaitingQuestion, let d = questionDeadline, startedAt > d {
            // Started after the window closed: not a question. Close the window, then judge it
            // as ordinary speech, so only a fresh "Hey Orion" can wake.
            timerToken += 1
            questionDeadline = nil
            state = .listening
            if case .none = WakeRule.match(text) {
                discardedSegments += 1
                return .questionTimedOut
            }
        }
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
            // A cough or an "um" is not the question: keep listening.
            if WakeRule.isNoise(text) { return nil }
            // "Hey Orion" again: still waiting for the question, with a fresh window.
            if case .bare = WakeRule.match(text) {
                startQuestionTimer()
                return .bare
            }
            timerToken += 1
            questionDeadline = nil
            state = .listening
            return .question(TranscriptCleanup.clean(text))
        default:
            return nil
        }
    }

    private func startQuestionTimer() {
        timerToken += 1
        let token = timerToken
        let deadline = now() + WakeTuning.questionWindow
        questionDeadline = deadline
        Task { [weak self] in
            guard let self else { return }
            await self.sleep(WakeTuning.questionWindow)
            // A segment that started in time is waited for, through its transcription.
            // Bounded: a segment is capped at 10 s, so this never waits past the cap plus slack.
            let giveUp = deadline + .seconds(Double(WakeTuning.maxSegmentSamples) / 16_000 + 5)
            while token == self.timerToken, self.state == .awaitingQuestion, self.now() < giveUp,
                  self.collector.inSegment || self.held != nil {
                await self.sleep(.milliseconds(100))
            }
            guard token == self.timerToken, self.state == .awaitingQuestion else { return }
            self.questionDeadline = nil
            self.state = .listening
            await self.onWake?(.questionTimedOut, self.now())
        }
    }
}
