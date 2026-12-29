import Foundation
import Observation

/// Sends the popup's input to the brain and feeds its chat notifications into the store.
@Observable
final class ChatController {
    static let goneMessage = "That conversation is gone."
    static let unreachable = "Can't reach the brain. It should be back in a few seconds."

    @ObservationIgnored private let brain: any BrainRPC
    let store: ChatStore
    @ObservationIgnored private let now: () -> Date

    @ObservationIgnored private let speaker: Speaker?
    @ObservationIgnored private let speakSetting: () -> SpeakReplies
    @ObservationIgnored private var sentences = SentenceBuffer()
    /// Everything in this reply so far may go to an online voice. One private piece keeps the rest here.
    @ObservationIgnored private var cloudOK = true
    /// A reply the owner talked over: its remaining sentences are not spoken.
    @ObservationIgnored private var mutedRequestId: String?
    /// The finished reply is still being read out; the next end of speech is its end.
    /// Holds the speaker's generation, so anything that stops the speaker also ends this.
    @ObservationIgnored private var replyBeingSpoken: Int?
    /// Any new turn drops a waiting action card (a spoken yes or no never gets here).
    let confirm: ConfirmationCenter?
    /// The command a routine's name stands for, in the owner's own words.
    @ObservationIgnored var routine: (String) -> String? = { _ in nil }

    init(brain: any BrainRPC, store: ChatStore, now: @escaping () -> Date = Date.init,
         speaker: Speaker? = nil, speakSetting: @escaping () -> SpeakReplies = { .voiceTurns },
         confirm: ConfirmationCenter? = nil) {
        self.brain = brain
        self.store = store
        self.now = now
        self.speaker = speaker
        self.speakSetting = speakSetting
        self.confirm = confirm
    }

    func submit(origin: ChatStore.TurnOrigin = .typed) async {
        let text = store.input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        store.input = ""
        await send(text, origin: origin)
    }

    /// Sends a command the owner scheduled earlier. What they are typing now stays where it is.
    func runScheduled(_ command: String) async { await send(command, origin: .scheduled) }

    private func send(_ said: String, origin: ChatStore.TurnOrigin) async {
        // The transcript shows what will run, and both policy checks judge those words.
        let text = routine(said) ?? said
        silence()
        confirm?.cancelAll()
        await cancelActive()
        store.beginUserTurn(text, at: now(), origin: origin)
        do {
            let r = try await brain.call("chat.send", ChatSendParams(text: text, sessionId: store.sessionId, origin: origin), as: ChatSendResult.self)
            store.attachRequest(r.requestId)
        } catch BrainClientError.rpc(_, let message) {
            if message == Self.goneMessage { store.forgetSession() }
            store.showError(message, at: now())
        } catch {
            store.showError(Self.unreachable, at: now())
        }
    }

    func stop() async {
        silence()
        confirm?.cancelAll()
        await cancelActive()
    }

    func handle(_ n: BrainNotification) {
        speak(n)
        store.apply(n, at: now())
    }

    func takeReplyBeingSpoken() -> Bool {
        defer { replyBeingSpoken = nil }
        return replyBeingSpoken != nil && replyBeingSpoken == speaker?.generation
    }

    private func silence() {
        cloudOK = true
        replyBeingSpoken = nil
        sentences = SentenceBuffer()
        mutedRequestId = nil
        speaker?.stop()
    }

    /// Stops feeding the running reply to the speaker (the owner started talking over it).
    func muteActiveReply() {
        replyBeingSpoken = nil
        sentences = SentenceBuffer()
        mutedRequestId = store.activeRequestId
    }

    /// Speaks the active reply again after a held-key yes or no: that was an answer to a card, not
    /// the owner talking over the reply.
    func unmuteActiveReply() {
        guard mutedRequestId != nil, mutedRequestId == store.activeRequestId else { return }
        sentences = SentenceBuffer()
        mutedRequestId = nil
    }

    /// Feeds the active reply's text to the speaker, a sentence at a time.
    private func speak(_ n: BrainNotification) {
        if case .chatDelta(let rid, _, false) = n, rid == store.activeRequestId { cloudOK = false }
        guard let speaker, store.activeRequestId != mutedRequestId,
              SpeechPolicy.shouldSpeak(origin: store.origin, setting: speakSetting(),
                                       hour: Calendar.current.component(.hour, from: now())) else { return }
        switch n {
        case .chatDelta(let rid, let text, _) where rid == store.activeRequestId:
            sentences.add(text).forEach { speaker.enqueue($0, cloudOK: cloudOK) }
        case .chatDone(let rid, _) where rid == store.activeRequestId:
            if let rest = sentences.flush() { speaker.enqueue(rest, cloudOK: cloudOK) }
            replyBeingSpoken = speaker.isSpeaking ? speaker.generation : nil
        case .chatError(let rid, _) where rid == store.activeRequestId:
            _ = sentences.flush()
        default: break
        }
    }

    func refreshConversations() async {
        if let r = try? await brain.call("chat.sessions.list", SessionsListParams(limit: 50), as: SessionsListResult.self) {
            store.conversations = r.sessions
            if store.sessionId == nil, !store.turns.isEmpty, let first = r.sessions.first { store.adopt(first.id) }
        }
    }

    func open(_ id: String) async {
        silence()
        confirm?.cancelAll()
        await cancelActive()
        do {
            let r = try await brain.call("chat.session.get", SessionGetParams(id: id), as: SessionGetResult.self)
            store.load(r.id, messages: r.messages)
        } catch BrainClientError.rpc(_, let message) {
            // The open conversation is untouched, so keep sending to it.
            store.showError(message, at: now())
        } catch {
            store.showError(Self.unreachable, at: now())
        }
    }

    func newConversation() async {
        silence()
        confirm?.cancelAll()
        await cancelActive()
        do {
            let r = try await brain.call("chat.session.new", EmptyParams(), as: SessionNewResult.self)
            store.startNew(id: r.id)
        } catch BrainClientError.rpc(_, let message) {
            store.showError(message, at: now())
        } catch {
            store.showError(Self.unreachable, at: now())
        }
    }

    /// Cancels the running reply (best effort: a dead socket still ends it locally).
    private func cancelActive() async {
        guard let rid = store.activeRequestId else { return }
        store.markCancelled()
        _ = try? await brain.call("chat.cancel", ChatCancelParams(requestId: rid), as: OkResult.self)
    }
}
