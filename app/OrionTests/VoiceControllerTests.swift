import Foundation
import Testing
@testable import Orion

private final class VCSTT: SpeechToText {
    var text = ""
    func transcribe(_ samples16k: [Float]) async throws -> String { text }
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
private final class VCMic: AudioInput {
    var permission: MicPermission = .granted
    var starts = 0, stops = 0
    var output: VCOutput?
    func requestPermission() async -> Bool { permission == .granted }
    func start() throws { starts += 1; output?.log.append("mic.start") }
    func stop() -> [Float] { stops += 1; return [0.1, 0.2] }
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

    init(stall: Bool = false, ready: Bool = true, setting: SpeakReplies = .voiceTurns) async {
        brain.replies["chat.send"] = .success(#"{"request_id":"r1"}"#)
        brain.replies["chat.cancel"] = .success(#"{"ok":true}"#)
        mic.output = out
        models = VoiceModels(dir: URL(filePath: "/tmp/orion-vc-test"), loader: VCLoader(stt: stt, tts: tts, stall: stall))
        speaker = Speaker(tts: tts, output: out)
        chat = ChatController(brain: brain, store: store, speaker: speaker, speakSetting: { setting })
        voice = VoiceController(mic: mic, models: models, speaker: speaker, store: store, chat: chat, latency: latency)
        if ready { await models.warm() }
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
        #expect(r.brain.calls.last?.params == #"{"text":"Hey Orion, is 91 prime"}"#)
        #expect(r.store.origin == .voice)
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
        r.store.input = "hi"; await r.chat.submit(origin: .voice)
        await reply(r, "Hello there.")
        #expect(r.tts.sentences == ["Hello there."])
    }

    @Test func eachSentenceIsSpokenAsItArrives() async {
        let r = await Rig()
        r.store.input = "hi"; await r.chat.submit(origin: .voice)
        r.chat.handle(.chatDelta(requestId: "r1", text: "One."))
        await settle { !r.tts.sentences.isEmpty }
        #expect(r.tts.sentences == ["One."])
    }

    @Test func talkingOverAReplyMutesItsRemainingSentences() async {
        let r = await Rig()
        r.store.input = "hi"; await r.chat.submit(origin: .voice)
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
}
