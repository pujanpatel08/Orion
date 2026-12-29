import Foundation
import Observation

enum VoiceState: Equatable { case idle, listening, transcribing, unavailable, wakeListening }

/// Push-to-talk: hold to record, release to transcribe and send as a voice turn.
@Observable
final class VoiceController {
    private(set) var state: VoiceState = .idle
    private(set) var note: String?
    /// The owner is speaking to Orion right now.
    var isCapturing: Bool { state != .idle && state != .unavailable }

    @ObservationIgnored private let mic: any AudioInput
    @ObservationIgnored private let models: VoiceModels
    @ObservationIgnored private let speaker: Speaker
    @ObservationIgnored private let store: ChatStore
    @ObservationIgnored private let chat: ChatController
    @ObservationIgnored private let latency: VoiceLatency?
    @ObservationIgnored private let wake: WakeListener?
    @ObservationIgnored private let showPopup: () -> Void
    @ObservationIgnored private let confirm: ConfirmationCenter?
    @ObservationIgnored private var pendingBegin: Task<Void, Never>?

    static let notHeard = "Didn't catch that."
    static let denied = "Orion can't hear you. Allow the microphone in System Settings."
    static let micFailed = "Orion can't use the microphone right now."

    init(mic: any AudioInput, models: VoiceModels, speaker: Speaker, store: ChatStore, chat: ChatController,
         latency: VoiceLatency? = nil, wake: WakeListener? = nil, showPopup: @escaping () -> Void = {},
         confirm: ConfirmationCenter? = nil) {
        self.mic = mic
        self.models = models
        self.speaker = speaker
        self.store = store
        self.chat = chat
        self.latency = latency
        self.wake = wake
        self.showPopup = showPopup
        self.confirm = confirm
    }

    /// The card that was showing when the owner started speaking: a spoken yes or no answers
    /// that card and no other.
    @ObservationIgnored private var heldCardId: String?

    func begin() async {
        // Seen at key-down, but only kept once the recording really starts (performBegin).
        let cardAtKeyDown = confirm?.pending?.callId
        let task = Task { await self.performBegin(cardAtKeyDown: cardAtKeyDown) }
        pendingBegin = task
        await task.value
    }

    private func performBegin(cardAtKeyDown: String?) async {
        if state == .wakeListening {
            wake?.cancelQuestion()
            state = .idle
        }
        guard state == .idle || state == .unavailable else { return }
        note = nil
        speaker.stop()
        chat.muteActiveReply()
        switch models.readiness {
        case .ready: break
        case .loading(let p): note = "Getting the voice ready… \(Int((p * 100).rounded()))%"; state = .idle; return
        default: note = "Getting the voice ready…"; state = .idle; return
        }
        var permission = mic.permission
        if permission == .undetermined { permission = await mic.requestPermission() ? .granted : .denied }
        guard permission == .granted else { note = Self.denied; state = .unavailable; return }
        wake?.pause(.pushToTalk)
        do {
            try mic.start()
            state = .listening
            heldCardId = cardAtKeyDown
        } catch {
            wake?.resume(.pushToTalk)
            note = Self.micFailed
            state = .idle
        }
    }

    func end() async {
        await pendingBegin?.value
        guard state == .listening else { return }
        latency?.endOfSpeech(.pushToTalk, at: .now)
        let samples = mic.stop()
        // Taken and cleared before the transcription await, so a later key press can't swap it.
        let card = heldCardId
        heldCardId = nil
        wake?.resume(.pushToTalk)
        state = .transcribing
        defer { state = .idle }
        var text = ""
        if let stt = models.stt, let raw = try? await stt.transcribe(samples) {
            text = TranscriptCleanup.clean(raw)
        }
        guard !text.isEmpty else { latency?.abandon(); note = Self.notHeard; return }
        latency?.transcriptReady(at: .now)
        await submitTranscript(text, heldCard: card)
    }

    /// A finished push-to-talk transcript. A held-key "yes" or "no" answers a waiting card from a
    /// push-to-talk turn instead of being sent as a message.
    func submitTranscript(_ text: String, heldCard: String? = nil) async {
        if let confirm, confirm.pending != nil, let yn = YesNoRule.match(text), confirm.answer(yn, callId: heldCard) {
            chat.unmuteActiveReply()
            return
        }
        store.input = text
        await chat.submit(origin: .pushToTalk)
    }

    /// Orion finished talking. If a wake reply ended by asking something, listen for the answer.
    func replySpoken() {
        // Taken once, so a timer line or voice preview spoken later never opens the mic.
        guard chat.takeReplyBeingSpoken(), state == .idle, store.origin == .wake, store.activeRequestId == nil, confirm?.pending == nil,
              let last = store.turns.last, last.role == .assistant, last.state == .done,
              last.text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?"),
              wake?.listenForAnswer() == true else { return }
        state = .wakeListening
    }

    /// A wake from the listener: "Hey Orion" with a command, a bare wake, or the question after one.
    func handleWake(_ e: WakeEvent, endedAt: ContinuousClock.Instant) async {
        switch e {
        case .heard:
            showPopup()
        case .bare:
            speaker.stop()
            chat.muteActiveReply()
            note = nil
            showPopup()
            state = .wakeListening
        case .command(let t), .question(let t):
            latency?.endOfSpeech(.wake, at: endedAt)
            latency?.transcriptReady(at: .now)
            showPopup()
            store.input = t
            await chat.submit(origin: .wake)
            if state == .wakeListening { state = .idle }
        case .questionTimedOut:
            if state == .wakeListening { state = .idle }
        }
    }
}
