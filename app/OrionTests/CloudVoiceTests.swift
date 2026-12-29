import Foundation
import Testing
@testable import Orion

private final class MemorySecret: SecretStore {
    var value: String?
    init(_ v: String? = nil) { value = v }
    func exists() -> Bool { value != nil }
    func get() -> String? { value }
    func set(_ v: String) -> Bool { value = v; return true }
    func remove() -> Bool { value = nil; return true }
}

private nonisolated final class StubHTTP: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = Data()
    nonisolated(unsafe) static var seen: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.seen.append(request)
        guard Self.status > 0 else { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class LocalTTS: TextToSpeech {
    var said: [String] = []
    func synthesize(_ s: String, voice: String) async throws -> [Float] { said.append(s); return [0.1] }
}
private final class FakeCloud: CloudSpeech {
    var said: [String] = []
    var answers = true
    func samples(_ s: String) async -> [Float]? { said.append(s); return answers ? [0.2] : nil }
}
private final class Out: AudioOutput {
    func play(_ s: [Float]) async {}
    func stopNow() {}
}

@MainActor @Suite(.serialized)
struct CloudVoiceTests {
    private let id = "abcDEF1234567890"
    private func make(_ status: Int, _ body: Data = Data([0, 64, 0, 64]), key: String? = "sk_test", now: @escaping () -> Date = Date.init) -> CloudVoice {
        StubHTTP.status = status; StubHTTP.body = body; StubHTTP.seen = []
        let d = UserDefaults(suiteName: "cloud-\(UUID().uuidString)")!
        let c = CloudVoice(secret: MemorySecret(key), defaults: d, session: CloudVoice.makeSession([StubHTTP.self]), now: now)
        c.voice = CloudVoiceChoice(voiceId: id, name: "Test")
        c.isOn = true
        return c
    }

    @Test func speaksAndSendsTheKeyOnlyInTheHeader() async {
        let c = make(200)
        #expect(await c.samples("Hello.") == [0.5, 0.5])
        let r = StubHTTP.seen[0]
        #expect(r.url?.absoluteString == "https://api.elevenlabs.io/v1/text-to-speech/\(id)?output_format=pcm_24000")
        #expect(r.value(forHTTPHeaderField: "xi-api-key") == "sk_test")
    }

    @Test func offOrTooLongSendsNothing() async {
        let c = make(200)
        #expect(await c.samples(String(repeating: "a", count: 601)) == nil)
        c.isOn = false
        #expect(await c.samples("Hello.") == nil)
        let none = make(200, key: nil)
        #expect(await none.samples("Hello.") == nil)
        #expect(StubHTTP.seen.isEmpty)
    }

    @Test(arguments: [0, 302, 401, 402, 429, 500]) func troubleFallsBackThenWaits(status: Int) async {
        var t = Date(timeIntervalSince1970: 0)
        let c = make(status, now: { t })
        #expect(await c.samples("One.") == nil)
        #expect(await c.samples("Two.") == nil)
        #expect(StubHTTP.seen.count == 1)
        #expect(c.note?.hasSuffix("Using the Mac voice.") == true)
        t = Date(timeIntervalSince1970: 3601)
        StubHTTP.status = 200
        #expect(await c.samples("Three.") != nil)
        #expect(c.note == nil)
    }

    @Test func badAudioIsRefused() async {
        #expect(await make(200, Data([1, 2, 3])).samples("Hi.") == nil)
        #expect(await make(200, Data()).samples("Hi.") == nil)
    }

    @Test func voiceIDsCannotChangeTheAddress() {
        #expect(CloudVoice.speechRequest("x", voice: "../../v1/user1", key: "k") == nil)
        #expect(CloudVoice.speechRequest("x", voice: "abcdefgh?x=1", key: "k") == nil)
    }

    @Test func connectKeepsOnlyAKeyThatWorks() async {
        let bad = make(401, key: nil)
        await bad.connect(key: "sk_wrong")
        #expect(!bad.hasKey)
        let good = make(200, Data(#"{"voices":[{"voice_id":"voiceAAAA1111","name":"Ana"},{"voice_id":"bad/id","name":"X"}],"has_more":false}"#.utf8), key: nil)
        await good.connect(key: " sk_right\n")
        #expect(good.hasKey)
        #expect(good.voices.map(\.voiceId) == ["voiceAAAA1111"])
        #expect(good.voice?.name == "Ana")
        good.removeKey()
        #expect(!good.hasKey && !good.isOn)
    }

    @Test func speakerAsksTheCloudOnlyForClearedSentences() async {
        let tts = LocalTTS(), cloud = FakeCloud()
        let speaker = Speaker(tts: tts, output: Out())
        speaker.cloud = cloud
        speaker.enqueue("Private.")
        speaker.enqueue("Plain.", cloudOK: true)
        while speaker.isSpeaking { await Task.yield() }
        #expect(tts.said == ["Private."] && cloud.said == ["Plain."])
        cloud.answers = false
        speaker.enqueue("Again.", cloudOK: true)
        while speaker.isSpeaking { await Task.yield() }
        #expect(tts.said == ["Private.", "Again."])
    }

    @Test func aMissingMarkMeansPrivate() throws {
        let plain = try BrainNotification.decode(method: "chat.delta", params: Data(#"{"request_id":"r","text":"x"}"#.utf8))
        #expect(plain == .chatDelta(requestId: "r", text: "x", cloudOK: false))
        let ok = try BrainNotification.decode(method: "chat.delta", params: Data(#"{"request_id":"r","text":"x","cloud_ok":true}"#.utf8))
        #expect(ok == .chatDelta(requestId: "r", text: "x", cloudOK: true))
    }
}
