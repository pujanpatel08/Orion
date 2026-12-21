import Foundation
import Testing
@testable import Orion

private final class FakeSTT: SpeechToText {
    func transcribe(_ samples16k: [Float]) async throws -> String { "hello" }
}
private final class FakeTTS: TextToSpeech {
    func synthesize(_ sentence: String, voice: String) async throws -> [Float] { [0.1] }
}
private struct LoadFailure: LocalizedError { var errorDescription: String? { "disk full" } }

private final class FakeLoader: VoiceLoader, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    var calls: Int { lock.withLock { _calls } }
    let fail: Bool
    init(fail: Bool = false) { self.fail = fail }

    func load(dir: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> (any SpeechToText, any TextToSpeech) {
        lock.withLock { _calls += 1 }
        progress(0.5)
        try await Task.sleep(for: .milliseconds(50))
        if fail { throw LoadFailure() }
        return (FakeSTT(), FakeTTS())
    }
}

private final class FakeVAD: VoiceActivity {
    func reset() {}
    func process(_ chunk: [Float]) async throws -> VadEventKind? { nil }
}

private final class FakeVadLoader: VadLoader, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    var calls: Int { lock.withLock { _calls } }
    let fail: Bool
    init(fail: Bool = false) { self.fail = fail }

    func load(dir: URL) async throws -> any VoiceActivity {
        lock.withLock { _calls += 1 }
        try await Task.sleep(for: .milliseconds(50))
        if fail { throw LoadFailure() }
        return FakeVAD()
    }
}

@MainActor
struct VoiceModelsTests {
    private let dir = URL(filePath: "/tmp/orion-voice-test")

    @Test func trimDropsLeadingSilence() {
        #expect(trimLeadingSilence([0, 0.001, -0.01, 0.5, 0.0, 0.3]) == [0.5, 0.0, 0.3])
        #expect(trimLeadingSilence([0, 0.01, -0.02, 0.0]) == [])
        #expect(trimLeadingSilence([0.9, 0.0]) == [0.9, 0.0])
    }

    @Test func warmReportsReadyWithAFakeLoader() async {
        let models = VoiceModels(dir: dir, loader: FakeLoader())
        #expect(models.readiness == .notLoaded)
        await models.warm()
        #expect(models.readiness == .ready)
        #expect(models.stt != nil)
        #expect(models.tts != nil)
    }

    @Test func warmFailureIsReported() async {
        let models = VoiceModels(dir: dir, loader: FakeLoader(fail: true))
        await models.warm()
        guard case .failed(let message) = models.readiness else {
            Issue.record("expected failed, got \(models.readiness)"); return
        }
        #expect(!message.isEmpty)
        #expect(models.stt == nil)
    }

    @Test func warmTwiceLoadsOnce() async {
        let loader = FakeLoader()
        let models = VoiceModels(dir: dir, loader: loader)
        async let a: Void = models.warm()
        async let b: Void = models.warm()
        _ = await (a, b)
        await models.warm()
        #expect(loader.calls == 1)
        #expect(models.readiness == .ready)
    }

    @Test func warmVadLoadsOnceAndReportsReady() async {
        let vadLoader = FakeVadLoader()
        let models = VoiceModels(dir: dir, loader: FakeLoader(), vadLoader: vadLoader)
        #expect(models.vadReadiness == .notLoaded)
        async let a: Void = models.warmVad()
        async let b: Void = models.warmVad()
        _ = await (a, b)
        #expect(vadLoader.calls == 1)
        #expect(models.vadReadiness == .ready)
        #expect(models.vad != nil)
    }

    @Test func warmDoesNotLoadTheVad() async {
        let vadLoader = FakeVadLoader()
        let models = VoiceModels(dir: dir, loader: FakeLoader(), vadLoader: vadLoader)
        await models.warm()
        #expect(vadLoader.calls == 0)
        #expect(models.vad == nil)
    }

    @Test func warmVadFailureIsReported() async {
        let models = VoiceModels(dir: dir, loader: FakeLoader(), vadLoader: FakeVadLoader(fail: true))
        await models.warmVad()
        guard case .failed(let message) = models.vadReadiness else {
            Issue.record("expected failed, got \(models.vadReadiness)"); return
        }
        #expect(!message.isEmpty)
        #expect(models.vad == nil)
    }
}
