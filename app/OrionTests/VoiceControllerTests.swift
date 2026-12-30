import Foundation
import Testing
@testable import Orion

private final class VCSTT: SpeechToText {
    var text = ""
    var hold = false
    private var gate: CheckedContinuation<Void, Never>?
    var waiting: Bool { gate != nil }
    /// `hold` holds only the next call, which returns the text set when it began.
    func transcribe(_ samples16k: [Float]) async throws -> String {
        let t = text
        if hold { hold = false; await withCheckedContinuation { gate = $0 } }
        return t
    }
    func release() { hold = false; gate?.resume(); gate = nil }
}
private final class VCVAD: VoiceActivity {
    var script: [VadEventKind?] = []
    func reset() {}
    func process(_ chunk: [Float]) async throws -> VadEventKind? { script.isEmpty ? nil : script.removeFirst() }
}
private struct VCVadLoader: VadLoader {
    let vad: VCVAD
    func load(dir: URL) async throws -> any VoiceActivity { vad }
}
private final class VCTTS: TextToSpeech {
    private(set) var sentences: [String] = []
    func synthesize(_ sentence: String, voice: String) async throws -> [Float] {
        sentences.append(sentence)
        return [Float](repeating: 0.1, count: 240)
    }
}
private final class VCOutput: AudioOutput {
    var log: [String] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func play(_ samples24k: [Float]) async {
        log.append("play")
        await withCheckedContinuation { waiting.append($0) }
    }
    func stopNow() { log.append("stop") }
    func release() { let w = waiting; waiting = []; w.forEach { $0.resume() } }
}
private final class VCMic: StreamingAudioInput {
    var permission: MicPermission = .granted
    var starts = 0, stops = 0
    var output: VCOutput?
    private(set) var isStreaming = false
    private(set) var log: [String] = []
    private var continuation: AsyncStream<[Float]>.Continuation?
    func requestPermission() async -> Bool { permission == .granted }
    func start() throws {
        // Record mode and the stream never both own the mic.
        precondition(!isStreaming, "start while streaming")
        starts += 1; output?.log.append("mic.start"); log.append("start")
    }
    func stop() -> [Float] { stops += 1; log.append("stop"); return [0.1, 0.2] }
    func startStream() throws -> AsyncStream<[Float]> {
        log.append("startStream")
        isStreaming = true
        let (s, c) = AsyncStream<[Float]>.makeStream()
        continuation = c
        return s
    }
    func stopStream() {
        log.append("stopStream")
        isStreaming = false
        continuation?.finish(); continuation = nil
    }
    func clearLog() { log = [] }
    func yield() { continuation?.yield([Float](repeating: 0.1, count: 4096)) }
}
private struct VCLoader: VoiceLoader {
    let stt: VCSTT, tts: VCTTS
    var stall = false
    func load(dir: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> (any SpeechToText, any TextToSpeech) {
        if stall { progress(0.4); try await Task.sleep(for: .seconds(30)) }
        return (stt, tts)
    }
}

@MainActor
private struct Rig {
    let mic = VCMic(), out = VCOutput(), stt = VCSTT(), tts = VCTTS(), brain = FakeBrain()
    let store = ChatStore()
    var models: VoiceModels
    var speaker: Speaker
    var chat: ChatController
    var voice: VoiceController
    let latency = VoiceLatency(log: { _ in })
    let vad = VCVAD()
    var wake: WakeListener?
    let popupCounter = Counter()
    let confirm = ConfirmationCenter(timeout: .seconds(60))
    final class Counter { var n = 0 }

    init(stall: Bool = false, ready: Bool = true, setting: SpeakReplies = .voiceTurns, withWake: Bool = false) async {
        brain.replies["chat.send"] = .success(#"{"request_id":"r1"}"#)
        brain.replies["chat.cancel"] = .success(#"{"ok":true}"#)
        mic.output = out
        models = VoiceModels(dir: URL(filePath: "/tmp/orion-vc-test"), loader: VCLoader(stt: stt, tts: tts, stall: stall),
                             vadLoader: VCVadLoader(vad: vad))
        speaker = Speaker(tts: tts, output: out)
        chat = ChatController(brain: brain, store: store, speaker: speaker, speakSetting: { setting }, confirm: confirm)
        let sp = speaker
        let w: WakeListener? = withWake ? WakeListener(mic: mic, models: models, isSpeaking: { sp.isSpeaking }) : nil
        wake = w
        let counter = popupCounter
        voice = VoiceController(mic: mic, models: models, speaker: speaker, store: store, chat: chat, latency: latency,
                                wake: w, showPopup: { counter.n += 1 }, confirm: confirm)
        if let w {
            let v = voice
            w.onWake = { await v.handleWake($0, endedAt: $1) }
            sp.onFinished = { v.replySpoken() }
        }
        if ready { await models.warm() }
        if let w { await w.setEnabled(true) }
    }
}

@MainActor
struct VoiceControllerTests {
    private func settle(_ until: () -> Bool) async {
        for _ in 0..<200 { if until() { return }; try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func pushToTalkRecordsLatency() async {
        let r = await Rig()
        r.stt.text = "what is the time"
        await r.voice.begin()
        await r.voice.end()
        #expect(r.latency.last?.kind == .pushToTalk)
        #expect((r.latency.last?.transcriptMs ?? -1) >= 0)
    }

    @Test func holdThenReleaseSendsTheTranscriptAsAVoiceTurn() async {
        let r = await Rig()
        r.stt.text = "Hey Ryan, is 91 prime"
        await r.voice.begin()
        #expect(r.voice.state == .listening)
        await r.voice.end()
        #expect(r.brain.calls.last?.method == "chat.send")
        #expect(r.brain.calls.last?.params == #"{"origin":"push_to_talk","text":"Hey Orion, is 91 prime"}"#)
        #expect(r.store.origin == .pushToTalk)
        #expect(r.mic.starts == 1 && r.mic.stops == 1)
        #expect(r.voice.state == .idle)
    }

    @Test func emptyTranscriptSendsNothing() async {
        let r = await Rig()
        r.stt.text = "  "
        await r.voice.begin(); await r.voice.end()
        #expect(r.brain.calls.isEmpty)
        #expect(r.voice.note == "Didn't catch that.")
        #expect(r.voice.state == .idle)
    }

    @Test func deniedMicShowsTheNoteAndNeverRecords() async {
        let r = await Rig()
        r.mic.permission = .denied
        await r.voice.begin()
        #expect(r.voice.state == .unavailable)
        #expect(r.voice.note == "Orion can't hear you. Allow the microphone in System Settings.")
        await r.voice.end()
        #expect(r.mic.starts == 0 && r.brain.calls.isEmpty)
    }

    @Test func notReadyModelsShowProgress() async {
        let r = await Rig(stall: true, ready: false)
        let models = r.models
        Task { await models.warm() }
        await settle { models.readiness == .loading(0.4) }
        await r.voice.begin()
        #expect(r.voice.note == "Getting the voice ready… 40%")
        #expect(r.mic.starts == 0 && r.voice.state == .idle)
    }

    @Test func beginStopsSpeechFirst() async {
        let r = await Rig()
        r.speaker.enqueue("Talking.")
        await settle { r.out.log.contains("play") }
        await r.voice.begin()
        let stop = r.out.log.firstIndex(of: "stop"), start = r.out.log.firstIndex(of: "mic.start")
        #expect(stop != nil && start != nil && stop! < start!)
    }

    private func reply(_ r: Rig, _ text: String) async {
        r.chat.handle(.chatDelta(requestId: "r1", text: text))
        r.chat.handle(.chatDone(requestId: "r1", droppedSentences: 0))
        await settle { !r.tts.sentences.isEmpty }
    }

    @Test func typedTurnsAreNotSpokenByDefault() async {
        let r = await Rig()
        r.store.input = "hi"; await r.chat.submit()
        await reply(r, "Hello there.")
        try? await Task.sleep(for: .milliseconds(30))
        #expect(r.tts.sentences.isEmpty)
    }

    @Test func voiceTurnsAreSpoken() async {
        let r = await Rig()
        r.store.input = "hi"; await r.chat.submit(origin: .pushToTalk)
        await reply(r, "Hello there.")
        #expect(r.tts.sentences == ["Hello there."])
    }

    @Test func onePrivatePieceKeepsTheRestOfTheReplyOffTheOnlineVoice() async {
        final class Cloud: CloudSpeech {
            var said: [String] = []
            func samples(_ s: String) async -> [Float]? { said.append(s); return nil }
        }
        let r = await Rig(), cloud = Cloud()
        r.speaker.cloud = cloud
        r.store.input = "hi"; await r.chat.submit(origin: .pushToTalk)
        r.chat.handle(.chatDelta(requestId: "r1", text: "One.", cloudOK: true))
        r.chat.handle(.chatDelta(requestId: "r1", text: " Two."))
        r.chat.handle(.chatDelta(requestId: "r1", text: " Three.", cloudOK: true))
        for _ in 0..<60 { if r.tts.sentences.count == 3 { break }; r.out.release(); try? await Task.sleep(for: .milliseconds(10)) }
        #expect(cloud.said == ["One."])
    }

    @Test func aDashboardAnswerAfterCheckingIsNeverSentToTheOnlineVoice() async {
        final class Cloud: CloudSpeech {
            var said: [String] = []
            func samples(_ s: String) async -> [Float]? { said.append(s); return nil }
        }
        let r = await Rig(), cloud = Cloud()
        r.speaker.cloud = cloud
        r.store.input = "what's due today"; await r.chat.submit(origin: .wake)
        r.chat.handle(.chatDelta(requestId: "r1", text: "Checking. ", cloudOK: true))
        r.chat.handle(.chatDelta(requestId: "r1", text: "Essay at five. Quiz at six."))
        r.chat.handle(.chatDone(requestId: "r1", droppedSentences: 0))
        for _ in 0..<60 { if r.tts.sentences.count == 3 { break }; r.out.release(); try? await Task.sleep(for: .milliseconds(10)) }
        #expect(cloud.said == ["Checking."])
        #expect(r.tts.sentences == ["Checking.", "Essay at five.", "Quiz at six."])
    }

    @Test func eachSentenceIsSpokenAsItArrives() async {
        let r = await Rig()
        r.store.input = "hi"; await r.chat.submit(origin: .pushToTalk)
        r.chat.handle(.chatDelta(requestId: "r1", text: "One."))
        await settle { !r.tts.sentences.isEmpty }
        #expect(r.tts.sentences == ["One."])
    }

    @Test func talkingOverAReplyMutesItsRemainingSentences() async {
        let r = await Rig()
        r.store.input = "hi"; await r.chat.submit(origin: .pushToTalk)
        r.chat.handle(.chatDelta(requestId: "r1", text: "One."))
        await settle { r.out.log.contains("play") }
        await r.voice.begin()
        r.chat.handle(.chatDelta(requestId: "r1", text: " Two."))
        r.chat.handle(.chatDone(requestId: "r1", droppedSentences: 0))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(r.tts.sentences == ["One."])
    }

    @Test func alwaysSpeaksTypedTurns() async {
        let r = await Rig(setting: .always)
        r.store.input = "hi"; await r.chat.submit()
        await reply(r, "Hello there.")
        #expect(r.tts.sentences == ["Hello there."])
    }

    // MARK: - Wake turns

    @Test func pushToTalkPausesTheStreamFirst() async {
        let r = await Rig(withWake: true)
        #expect(r.mic.isStreaming)
        r.mic.clearLog()
        await r.voice.begin()
        #expect(r.mic.log == ["stopStream", "start"])
        r.stt.text = "what is the time"
        await r.voice.end()
        #expect(r.mic.log == ["stopStream", "start", "stop", "startStream"])
    }

    @Test func pushToTalkDuringWakeTranscriptionDropsTheWake() async {
        let r = await Rig(withWake: true)
        r.stt.text = "hey orion what time is it"
        r.stt.hold = true
        r.vad.script = [.speechStart, nil, .speechEnd]
        for _ in 0..<3 { r.mic.yield() }
        await settle { r.stt.waiting }
        #expect(r.stt.waiting)
        await r.voice.begin()
        #expect(r.voice.state == .listening)
        r.stt.release()
        await settle { false }
        #expect(!r.brain.calls.contains { $0.method == "chat.send" })
        #expect(r.voice.state == .listening)
    }

    @Test func wakeStillTranscribingAfterAWholePushToTalkIsDropped() async {
        let r = await Rig(withWake: true)
        r.stt.text = "hey orion what time is it"
        r.stt.hold = true
        r.vad.script = [.speechStart, nil, .speechEnd]
        for _ in 0..<3 { r.mic.yield() }
        await settle { r.stt.waiting }
        await r.voice.begin()
        r.stt.text = "push to talk words"
        await r.voice.end()
        #expect(r.mic.isStreaming && r.wake?.state == .listening)
        r.stt.release()
        await settle { false }
        let sends = r.brain.calls.filter { $0.method == "chat.send" }.map(\.params)
        #expect(sends == [#"{"origin":"push_to_talk","text":"push to talk words"}"#])
    }

    @Test func commandWakeIsAVoiceTurn() async {
        let r = await Rig()
        await r.voice.handleWake(.command("Hey Orion, is 91 prime"), endedAt: .now)
        #expect(r.brain.calls.last?.method == "chat.send")
        #expect(r.brain.calls.last?.params == #"{"origin":"wake","text":"Hey Orion, is 91 prime"}"#)
        #expect(r.store.origin == .wake)
        #expect(r.popupCounter.n == 1)
        #expect(r.latency.last?.kind == .wake)
    }

    @Test func bareWakeWaitsThenQuestionSends() async {
        let r = await Rig()
        await r.voice.handleWake(.bare, endedAt: .now)
        #expect(r.voice.state == .wakeListening)
        #expect(!r.brain.calls.contains { $0.method == "chat.send" })
        await r.voice.handleWake(.question("is 91 prime"), endedAt: .now)
        #expect(r.brain.calls.last?.method == "chat.send")
        #expect(r.brain.calls.last?.params == #"{"origin":"wake","text":"is 91 prime"}"#)
        #expect(r.voice.state == .idle)
    }

    @Test func aQuestionFromOrionIsAnsweredWithoutTheWakePhrase() async {
        let r = await Rig(withWake: true)
        await r.voice.handleWake(.command("Hey Orion, play something"), endedAt: .now)
        r.chat.handle(.chatDelta(requestId: "r1", text: "Jazz or rock?"))
        r.chat.handle(.chatDone(requestId: "r1", droppedSentences: 0))
        await settle { r.out.log.contains("play") }
        #expect(r.wake?.state == .listening)
        r.out.release()
        await settle { r.voice.state == .wakeListening }
        #expect(r.voice.state == .wakeListening && r.wake?.state == .awaitingQuestion)
    }

    @Test func aTimerLineAfterAQuestionDoesNotOpenTheMic() async {
        let r = await Rig(withWake: true)
        await r.voice.handleWake(.command("Hey Orion, play something"), endedAt: .now)
        r.chat.handle(.chatDelta(requestId: "r1", text: "Jazz or rock?"))
        r.chat.handle(.chatDone(requestId: "r1", droppedSentences: 0))
        await settle { r.out.log.contains("play") }
        r.out.release()
        await settle { r.voice.state == .wakeListening }
        await r.voice.handleWake(.questionTimedOut, endedAt: .now)
        r.wake?.cancelQuestion()
        r.speaker.enqueue("Your timer is done.")
        await settle { r.out.log.filter { $0 == "play" }.count == 2 }
        r.out.release()
        await settle { !r.speaker.isSpeaking }
        #expect(r.voice.state == .idle && r.wake?.state == .listening)
    }

    @Test func aVoicePreviewThatCutsOffAQuestionDoesNotOpenTheMic() async {
        let r = await Rig(withWake: true)
        await r.voice.handleWake(.command("Hey Orion, play something"), endedAt: .now)
        r.chat.handle(.chatDelta(requestId: "r1", text: "Jazz or rock?"))
        r.chat.handle(.chatDone(requestId: "r1", droppedSentences: 0))
        await settle { r.out.log.contains("play") }
        r.speaker.stop()
        r.speaker.enqueue("This is how I sound.")
        await settle { r.out.log.filter { $0 == "play" }.count == 2 }
        r.out.release()
        await settle { !r.speaker.isSpeaking }
        #expect(r.voice.state == .idle && r.wake?.state == .listening)
    }

    @Test func aPlainReplyDoesNotKeepListening() async {
        let r = await Rig(withWake: true)
        await r.voice.handleWake(.command("Hey Orion, pause"), endedAt: .now)
        r.chat.handle(.chatDelta(requestId: "r1", text: "Paused."))
        r.chat.handle(.chatDone(requestId: "r1", droppedSentences: 0))
        await settle { r.out.log.contains("play") }
        r.out.release()
        await settle { !r.speaker.isSpeaking }
        #expect(r.voice.state == .idle && r.wake?.state == .listening)
    }

    @Test func aYesStandsForTheRequestBeforeIt() {
        #expect(OwnerWords.latest(["quit Spotify", "Yes.", "Yes, quit it."]) == "quit Spotify")
        #expect(OwnerWords.latest(["quit Spotify", "yes but wait"]) == "yes but wait")
        #expect(OwnerWords.latest(["Yes."]) == "Yes.")
    }

    @Test func bareWakeTimeoutIsSilent() async {
        let r = await Rig()
        await r.voice.handleWake(.bare, endedAt: .now)
        await r.voice.handleWake(.questionTimedOut, endedAt: .now)
        #expect(r.voice.state == .idle && r.voice.note == nil)
        #expect(r.brain.calls.isEmpty)
    }

    @Test func wakeDuringAStreamingReplyStopsTheOldOne() async {
        let r = await Rig()
        r.store.input = "hi"; await r.chat.submit(origin: .pushToTalk)
        r.chat.handle(.chatDelta(requestId: "r1", text: "One."))
        await settle { r.out.log.contains("play") }
        r.brain.replies["chat.send"] = .success(#"{"request_id":"r2"}"#)
        await r.voice.handleWake(.command("Hey Orion, what now"), endedAt: .now)
        #expect(r.out.log.contains("stop"))
        #expect(r.brain.calls.map(\.method) == ["chat.send", "chat.cancel", "chat.send"])
        r.chat.handle(.chatDelta(requestId: "r1", text: " Two."))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(r.tts.sentences == ["One."])
    }

    @Test func bareWakeMutesTheOldReply() async {
        let r = await Rig()
        r.store.input = "hi"; await r.chat.submit(origin: .pushToTalk)
        r.chat.handle(.chatDelta(requestId: "r1", text: "One."))
        await settle { r.out.log.contains("play") }
        await r.voice.handleWake(.bare, endedAt: .now)
        #expect(r.out.log.contains("stop"))
        r.chat.handle(.chatDelta(requestId: "r1", text: " Two."))
        r.chat.handle(.chatDone(requestId: "r1", droppedSentences: 0))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(r.tts.sentences == ["One."])
    }

    // MARK: - Spoken yes and no

    private func card(_ id: String = "c1") -> ActionRequest {
        ActionRequest(callId: id, requestId: "r1", tool: "quit_app", args: .object(["name": .string("Xcode")]),
                      tier: .confirm, reason: "not_named", summary: "Quit Xcode", tainted: false)
    }
    private func sends(_ r: Rig) -> [String] { r.brain.calls.filter { $0.method == "chat.send" }.map(\.params) }

    @Test func pttYesConfirms() async {
        let r = await Rig()
        let ask = Task { await r.confirm.ask(card(), origin: .pushToTalk) }
        await settle { r.confirm.pending != nil }
        r.stt.text = "yes"
        await r.voice.begin(); await r.voice.end()
        #expect(await ask.value == .confirmed)
        #expect(sends(r).isEmpty)
    }

    @Test func replyAfterASpokenYesIsStillSpoken() async {
        // Holding the key mutes the running reply; a held-key yes is an answer, not talking over it.
        let r = await Rig()
        r.stt.text = "quit xcode"
        await r.voice.begin(); await r.voice.end()
        let ask = Task { await r.confirm.ask(card(), origin: .pushToTalk) }
        await settle { r.confirm.pending != nil }
        r.stt.text = "yes"
        await r.voice.begin(); await r.voice.end()
        #expect(await ask.value == .confirmed)
        await reply(r, "Done.")
        #expect(r.tts.sentences.contains("Done."))
    }

    @Test func pttNoDeclines() async {
        let r = await Rig()
        let ask = Task { await r.confirm.ask(card(), origin: .pushToTalk) }
        await settle { r.confirm.pending != nil }
        r.stt.text = "No thanks."
        await r.voice.begin(); await r.voice.end()
        #expect(await ask.value == .declined)
        #expect(sends(r).isEmpty)
    }

    @Test func pttOtherWordsGoToTheBrainAndDropTheCard() async {
        let r = await Rig()
        let ask = Task { await r.confirm.ask(card(), origin: .pushToTalk) }
        await settle { r.confirm.pending != nil }
        r.stt.text = "what time is it"
        await r.voice.begin(); await r.voice.end()
        #expect(await ask.value == .cancelled)
        #expect(sends(r) == [#"{"origin":"push_to_talk","text":"what time is it"}"#])
    }

    @Test func aCardThatAppearsAfterKeyDownIsNotAnsweredByThatRecording() async {
        let r = await Rig()
        r.stt.text = "yes"
        await r.voice.begin()
        let ask = Task { await r.confirm.ask(card("c9"), origin: .pushToTalk) }
        await settle { r.confirm.pending?.callId == "c9" }
        await r.voice.end()
        #expect(await ask.value == .cancelled)
        #expect(sends(r) == [#"{"origin":"push_to_talk","text":"yes"}"#])
    }

    @Test func aCardThatChangesDuringTheUtteranceIsNotConfirmed() async {
        let r = await Rig()
        let first = Task { await r.confirm.ask(card("c1"), origin: .pushToTalk) }
        await settle { r.confirm.pending?.callId == "c1" }
        r.stt.text = "yes"
        await r.voice.begin()
        let second = Task { await r.confirm.ask(card("c2"), origin: .pushToTalk) }
        await settle { r.confirm.pending?.callId == "c2" }
        await r.voice.end()
        #expect(await first.value == .cancelled)
        #expect(await second.value == .cancelled)   // "yes" went out as an ordinary message
        #expect(sends(r) == [#"{"origin":"push_to_talk","text":"yes"}"#])
    }

    @Test func wakeYesDoesNotConfirm() async {
        let r = await Rig()
        let ask = Task { await r.confirm.ask(card(), origin: .wake) }
        await settle { r.confirm.pending != nil }
        await r.voice.handleWake(.command("Hey Orion, yes"), endedAt: .now)
        #expect(await ask.value == .cancelled)
        #expect(sends(r) == [#"{"origin":"wake","text":"Hey Orion, yes"}"#])
    }

    @Test func yesInAWakeCardIsNotTakenFromPushToTalk() async {
        // The card came from a wake turn, so even a held-key "yes" is an ordinary message.
        let r = await Rig()
        let ask = Task { await r.confirm.ask(card(), origin: .wake) }
        await settle { r.confirm.pending != nil }
        r.stt.text = "yes"
        await r.voice.begin(); await r.voice.end()
        #expect(await ask.value == .cancelled)
        #expect(sends(r) == [#"{"origin":"push_to_talk","text":"yes"}"#])
    }

    @Test func typedYesDoesNotConfirm() async {
        let r = await Rig()
        let ask = Task { await r.confirm.ask(card(), origin: .typed) }
        await settle { r.confirm.pending != nil }
        r.store.input = "yes"
        await r.chat.submit()
        #expect(await ask.value == .cancelled)
        #expect(sends(r) == [#"{"origin":"typed","text":"yes"}"#])
    }
}
