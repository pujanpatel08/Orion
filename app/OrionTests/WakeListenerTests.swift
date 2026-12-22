import Foundation
import Testing
@testable import Orion

private final class WLMic: StreamingAudioInput {
    var permission: MicPermission = .granted
    var grantOnRequest = true
    private(set) var starts = 0, stops = 0
    private(set) var isStreaming = false
    private var continuation: AsyncStream<[Float]>.Continuation?
    func requestPermission() async -> Bool { grantOnRequest }
    func start() throws {}
    func stop() -> [Float] { [] }
    func startStream() throws -> AsyncStream<[Float]> {
        starts += 1
        isStreaming = true
        let (s, c) = AsyncStream<[Float]>.makeStream()
        continuation = c
        return s
    }
    func stopStream() {
        stops += 1
        isStreaming = false
        continuation?.finish()
        continuation = nil
    }
    func yield(_ s: [Float] = [Float](repeating: 0.1, count: 4096)) { continuation?.yield(s) }
}

private final class WLVAD: VoiceActivity {
    var script: [VadEventKind?] = []
    private(set) var processed = 0, resets = 0
    func reset() { resets += 1 }
    func process(_ chunk: [Float]) async throws -> VadEventKind? {
        processed += 1
        return script.isEmpty ? nil : script.removeFirst()
    }
}

private final class WLSTT: SpeechToText {
    var text = ""
    var gate: CheckedContinuation<Void, Never>?
    var hold = false
    private(set) var lengths: [Int] = []
    func transcribe(_ samples16k: [Float]) async throws -> String {
        lengths.append(samples16k.count)
        if hold { await withCheckedContinuation { gate = $0 } }
        return text
    }
    func release() { gate?.resume(); gate = nil }
}

private final class WLTTS: TextToSpeech {
    func synthesize(_ sentence: String, voice: String) async throws -> [Float] { [0.1] }
}

private struct WLLoader: VoiceLoader {
    let stt: WLSTT
    func load(dir: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> (any SpeechToText, any TextToSpeech) {
        (stt, WLTTS())
    }
}

private struct WLVadLoader: VadLoader {
    let vad: WLVAD
    func load(dir: URL) async throws -> any VoiceActivity { vad }
}

private struct WLFailingVadLoader: VadLoader {
    struct Offline: Error {}
    func load(dir: URL) async throws -> any VoiceActivity { throw Offline() }
}

@MainActor
private final class WLRig {
    let mic = WLMic(), stt = WLSTT(), vad = WLVAD()
    let models: VoiceModels
    var speaking = false
    var t = ContinuousClock.now
    var sleeper: CheckedContinuation<Void, Never>?
    var events: [WakeEvent] = []
    var listener: WakeListener!

    init(vadLoader: (any VadLoader)? = nil) {
        models = VoiceModels(dir: URL(filePath: "/tmp/orion-wake-test"), loader: WLLoader(stt: stt),
                             vadLoader: vadLoader ?? WLVadLoader(vad: vad))
        listener = WakeListener(mic: mic, models: models, isSpeaking: { [unowned self] in speaking },
                                now: { [unowned self] in t },
                                sleep: { [unowned self] _ in await withCheckedContinuation { sleeper = $0 } })
        listener.onWake = { [unowned self] e, _ in events.append(e) }
    }

    func settle() async { try? await Task.sleep(for: .milliseconds(20)); for _ in 0..<20 { await Task.yield() } }
    func on() async { await listener.setEnabled(true); await settle() }
    func say(_ text: String) async {
        stt.text = text
        vad.script = [.speechStart, nil, .speechEnd, nil]
        for _ in 0..<4 { mic.yield() }
        await settle()
    }
    func fireSleeper() async { sleeper?.resume(); sleeper = nil; await settle() }
}

@MainActor
struct WakeListenerTests {
    @Test func offNeverStreams() async {
        let r = WLRig()
        #expect(r.listener.state == .off)
        r.listener.pause(.asleep); r.listener.resume(.asleep)
        await r.settle()
        #expect(r.mic.starts == 0 && r.listener.state == .off)
    }

    @Test func deniedNeverStreams() async {
        let r = WLRig()
        r.mic.permission = .denied
        await r.on()
        #expect(r.listener.pauses.contains(.micDenied))
        #expect(r.listener.note == VoiceController.denied)
        #expect(r.mic.starts == 0)
    }

    @Test func turningOffStopsTheStream() async {
        let r = WLRig()
        await r.on()
        #expect(r.mic.isStreaming && r.listener.state == .listening)
        await r.listener.setEnabled(false)
        #expect(r.mic.stops == 1 && r.listener.state == .off && !r.mic.isStreaming)
    }

    @Test func commandWakeSendsTheCleanedText() async {
        let r = WLRig()
        await r.on()
        await r.say("hey ryan what time is it in tokyo")
        #expect(r.events == [.command("hey Orion what time is it in tokyo")])
        #expect(r.listener.wakeCount == 1)
    }

    @Test func nonWakeSpeechIsDropped() async {
        let r = WLRig()
        await r.on()
        await r.say("I think we should get lunch")
        await r.say("Ryanair has cheap flights")
        #expect(r.events.isEmpty && r.listener.discardedSegments == 2)
        func holds(_ v: Any) -> Bool {
            var found = false
            for c in Mirror(reflecting: v).children {
                if "\(c.value)".contains("lunch") { found = true }
                if holds(c.value) { found = true }
            }
            return found
        }
        #expect(!holds(r.listener))
    }

    @Test func bareWakeThenQuestion() async {
        let r = WLRig()
        await r.on()
        await r.say("Hey Orion")
        #expect(r.events == [.bare] && r.listener.state == .awaitingQuestion)
        await r.say("what time is it in tokyo")
        #expect(r.events == [.bare, .question("what time is it in tokyo")] && r.listener.state == .listening)
    }

    @Test func speechStartingAfterTheWindowIsNeverAQuestion() async {
        let r = WLRig()
        await r.on()
        await r.say("Hey Orion")
        r.t = r.t + .seconds(11)
        await r.say("and then the detective opened the door")
        #expect(r.events == [.bare, .questionTimedOut] && r.listener.state == .listening)
        await r.say("Hey Orion what time is it")
        #expect(r.events.last == .command("Hey Orion what time is it"))
    }

    @Test func micEndingTheStreamItselfSaysSo() async {
        let r = WLRig()
        await r.on()
        r.mic.stopStream()
        await r.settle()
        #expect(r.listener.state == .paused && r.listener.note == VoiceController.micFailed)
    }

    @Test func bareWakeThenSilenceTimesOut() async {
        let r = WLRig()
        await r.on()
        await r.say("Orion")
        await r.fireSleeper()
        #expect(r.events == [.bare, .questionTimedOut] && r.listener.state == .listening)
    }

    @Test func deafWhileSpeakingAndForTheTail() async {
        let r = WLRig()
        await r.on()
        r.speaking = true
        r.mic.yield()
        await r.settle()
        r.speaking = false
        r.t = r.t + .milliseconds(400)
        r.stt.text = "hey orion stop"
        r.vad.script = [nil, .speechEnd]
        r.mic.yield(); r.mic.yield()
        await r.settle()
        #expect(r.events.isEmpty && r.vad.processed == 0 && r.vad.resets > 0)
        r.t = r.t + .milliseconds(200)
        await r.say("hey orion hi")
        #expect(r.events == [.command("hey orion hi")])
    }

    @Test func pauseStopsAndResumeRestarts() async {
        let r = WLRig()
        await r.on()
        r.listener.pause(.asleep)
        #expect(!r.mic.isStreaming && r.listener.state == .paused)
        r.listener.resume(.asleep)
        #expect(r.mic.isStreaming && r.listener.state == .listening)
    }

    @Test func pauseDuringTranscriptionDropsTheResult() async {
        let r = WLRig()
        await r.on()
        r.stt.hold = true
        await r.say("hey orion hello")
        r.listener.pause(.pushToTalk)
        r.stt.release()
        await r.settle()
        #expect(r.events.isEmpty)
    }

    @Test func questionStillTranscribingWhenTheWindowEndsIsKept() async {
        let r = WLRig()
        await r.on()
        await r.say("Hey Orion")
        r.stt.hold = true
        await r.say("what time is it in tokyo")
        await r.fireSleeper()
        #expect(r.events == [.bare] && r.listener.state == .awaitingQuestion)
        r.stt.release()
        await r.settle()
        #expect(r.events == [.bare, .question("what time is it in tokyo")] && r.listener.state == .listening)
    }

    @Test func secondOnKeepsListening() async {
        let r = WLRig()
        await r.on()
        await r.on()
        #expect(r.listener.state == .listening && r.mic.starts == 1)
    }

    @Test func failedLoadSaysSoAndNeverStreams() async {
        let r = WLRig(vadLoader: WLFailingVadLoader())
        await r.on()
        #expect(r.listener.state == .paused && r.listener.note == WakeListener.notReady)
        #expect(r.mic.starts == 0)
    }

    // MARK: - Listening on, and joining pauses

    @Test func noiseDoesNotEndTheQuestionWindow() async {
        let r = WLRig()
        await r.on()
        await r.say("Hey Orion")
        await r.say("")
        await r.say("Um.")
        #expect(r.events == [.bare] && r.listener.state == .awaitingQuestion)
        await r.say("open Spotify")
        #expect(r.events == [.bare, .question("open Spotify")])
    }

    @Test func heyOrionTwiceKeepsWaiting() async {
        let r = WLRig()
        await r.on()
        await r.say("Hey Orion")
        await r.say("Hey Orion.")
        #expect(r.events == [.bare, .bare] && r.listener.state == .awaitingQuestion)
    }

    @Test func anAnswerNeedsNoWakePhrase() async {
        let r = WLRig()
        await r.on()
        #expect(r.listener.listenForAnswer())
        await r.say("the second one")
        #expect(r.events == [.question("the second one")])
        await r.say("and then she left")
        #expect(r.events.count == 1 && r.listener.state == .listening)
    }

    @Test func aShortPauseDoesNotSplitTheRequest() async {
        let r = WLRig()
        await r.on()
        r.stt.text = "Hey Orion, open Chrome and"
        r.vad.script = [.speechStart, .speechEnd, nil, nil]
        for _ in 0..<4 { r.mic.yield() }
        await r.settle()
        #expect(r.events.isEmpty)  // sounds unfinished: still waiting
        await r.say("Hey Orion, open Chrome and go to YouTube")
        #expect(r.events == [.command("Hey Orion, open Chrome and go to YouTube")])
        #expect(r.stt.lengths.last == 7 * 4096)  // both halves and the pause, nothing twice
    }

    @Test func anUnfinishedRequestIsSentAfterALongerSilence() async {
        let r = WLRig()
        await r.on()
        await r.say("Hey Orion, open Chrome and")
        #expect(r.events.isEmpty)
        for _ in 0..<3 { r.mic.yield() }
        await r.settle()
        #expect(r.events == [.command("Hey Orion, open Chrome and")])
    }

    @Test func theNameIsHeardWhileStillTalking() async {
        let r = WLRig()
        await r.on()
        r.stt.text = "Hey Orion, what"
        r.vad.script = [.speechStart]
        for _ in 0..<4 { r.mic.yield() }
        await r.settle()
        #expect(r.events == [.heard])
        for _ in 0..<2 { r.mic.yield() }
        await r.settle()
        #expect(r.events == [.heard])  // once per sentence
    }

    @Test func otherTalkIsNotHeardEarly() async {
        let r = WLRig()
        await r.on()
        r.stt.text = "Ryan said that Orion"
        r.vad.script = [.speechStart]
        for _ in 0..<6 { r.mic.yield() }
        await r.settle()
        #expect(r.events.isEmpty)
    }

    @Test func joinedSpeechStaysUnderTheCap() async {
        let r = WLRig()
        await r.on()
        r.stt.text = "Hey Orion, open Chrome and"
        for _ in 0..<4 {  // 15 chunks each, always resuming after one quiet chunk
            r.vad.script = [.speechStart] + [VadEventKind?](repeating: nil, count: 13) + [.speechEnd, nil]
            for _ in 0..<16 { r.mic.yield() }
            await r.settle()
        }
        #expect((r.stt.lengths.max() ?? 0) <= WakeTuning.maxSegmentSamples)
        #expect(!r.events.isEmpty)  // what was held is sent, not lost
    }
}
