import Foundation
import Observation

/// An online voice. Nil means "use the Mac voice for this one".
protocol CloudSpeech: AnyObject {
    func samples(_ sentence: String) async -> [Float]?
}

nonisolated struct CloudVoiceChoice: Codable, Hashable, Identifiable {
    let voiceId: String
    let name: String?
    var id: String { voiceId }
}

/// ElevenLabs, off until the owner turns it on. It only gets sentences the brain cleared, and any trouble falls
/// back to the Mac voice.
@Observable
final class CloudVoice: CloudSpeech {
    static let onKey = "cloudVoiceOn", voiceKey = "cloudVoiceID", nameKey = "cloudVoiceName"
    static let model = "eleven_flash_v2_5"
    static let maxCharacters = 600
    /// After a slow or failed answer, replies use the Mac voice for this long instead of waiting on every sentence.
    static let pause: TimeInterval = 60

    var isOn: Bool { didSet { defaults.set(isOn, forKey: Self.onKey); retry() } }
    var voice: CloudVoiceChoice? {
        didSet { defaults.set(voice?.voiceId, forKey: Self.voiceKey); defaults.set(voice?.name, forKey: Self.nameKey); retry() }
    }
    private(set) var hasKey: Bool
    private(set) var voices: [CloudVoiceChoice] = []
    /// Why the Mac voice is speaking instead, or how connecting went.
    private(set) var note: String?
    private(set) var isConnecting = false

    @ObservationIgnored private let secret: any SecretStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var pausedUntil: Date?

    init(secret: any SecretStore = KeychainSecret(), defaults: UserDefaults = .standard,
         session: URLSession = CloudVoice.makeSession(), now: @escaping () -> Date = Date.init) {
        self.secret = secret
        self.defaults = defaults
        self.session = session
        self.now = now
        isOn = defaults.bool(forKey: Self.onKey)
        hasKey = secret.exists()
        voice = defaults.string(forKey: Self.voiceKey).map { CloudVoiceChoice(voiceId: $0, name: defaults.string(forKey: Self.nameKey)) }
    }

    static func makeSession(_ protocols: [AnyClass]? = nil) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 3
        c.timeoutIntervalForResource = 5
        c.httpCookieStorage = nil
        c.urlCache = nil
        if let protocols { c.protocolClasses = protocols }
        return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }

    func samples(_ sentence: String) async -> [Float]? {
        guard isOn, hasKey, let voice, sentence.count <= Self.maxCharacters,
              pausedUntil.map({ now() >= $0 }) ?? true, let key = secret.get(),
              let request = Self.speechRequest(sentence, voice: voice.voiceId, key: key) else { return nil }
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let samples = Self.floats(data) else { fail(status); return nil }
            note = nil
            return trimLeadingSilence(samples)
        } catch {
            // The owner cutting Orion off is not a failure.
            if !Task.isCancelled { fail(0) }
            return nil
        }
    }

    /// Checks the key by listing the account's voices, and keeps it only if that worked.
    func connect(key raw: String) async {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else {
            note = "That doesn't look like an ElevenLabs key."
            return
        }
        if await load(key) {
            guard secret.set(key) else { note = "Couldn't save the key in the Keychain."; return }
            hasKey = true
        }
    }

    /// The voice list, for the picker.
    func loadVoices() async {
        guard hasKey, voices.isEmpty, let key = secret.get() else { return }
        _ = await load(key)
    }

    func removeKey() {
        guard secret.remove() else { note = "Couldn't remove the key from the Keychain."; return }
        hasKey = false
        isOn = false
        voices = []
        voice = nil
        note = nil
    }

    private func load(_ key: String) async -> Bool {
        isConnecting = true
        defer { isConnecting = false }
        var request = URLRequest(url: URL(string: "https://api.elevenlabs.io/v2/voices?page_size=100")!)
        request.setValue(key, forHTTPHeaderField: "xi-api-key")
        guard let (data, response) = try? await session.data(for: request) else { note = Self.reason(0); return false }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let list = try? RPCCoding.decoder.decode(VoiceList.self, from: data) else {
            note = status == 403 ? "That key can't list voices. Give it access to Voices and Text to Speech." : Self.reason(status)
            return false
        }
        voices = list.voices.filter { Self.isVoiceID($0.voiceId) }
        if voice == nil || !voices.contains(where: { $0.voiceId == voice?.voiceId }) { voice = voices.first }
        note = voices.isEmpty ? "Your ElevenLabs account has no voices yet. Add one there first." : nil
        return true
    }

    private func retry() { pausedUntil = nil; note = nil }

    private func fail(_ status: Int) {
        note = Self.reason(status) + " Using the Mac voice."
        // A key or account problem won't fix itself: wait for a change in Settings, or an hour.
        pausedUntil = now().addingTimeInterval([401, 402, 403, 404].contains(status) ? 3600 : Self.pause)
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 401: "ElevenLabs didn't accept the key."
        case 402: "ElevenLabs needs a paid plan or more credits for this."
        case 403: "Your ElevenLabs key or plan doesn't allow this voice."
        case 404: "That voice is gone from ElevenLabs."
        case 429: "ElevenLabs is busy."
        default: "Couldn't reach ElevenLabs."
        }
    }

    static func speechRequest(_ text: String, voice: String, key: String) -> URLRequest? {
        guard isVoiceID(voice), let url = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voice)?output_format=pcm_24000"),
              let body = try? JSONEncoder().encode(["text": text, "model_id": model]) else { return nil }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.httpBody = body
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(key, forHTTPHeaderField: "xi-api-key")
        return r
    }

    /// The ID goes into the address, so only plain letters and digits pass.
    static func isVoiceID(_ id: String) -> Bool {
        (8...64).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// 16-bit little-endian mono, as `pcm_24000` sends it.
    static func floats(_ data: Data) -> [Float]? {
        guard !data.isEmpty, data.count.isMultiple(of: 2) else { return nil }
        let b = [UInt8](data)
        return stride(from: 0, to: b.count, by: 2).map { Float(Int16(bitPattern: UInt16(b[$0]) | UInt16(b[$0 + 1]) << 8)) / 32768 }
    }

    private struct VoiceList: Decodable { let voices: [CloudVoiceChoice] }
}

/// The key goes to api.elevenlabs.io and nowhere it might point to.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                                newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
