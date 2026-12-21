import Foundation

/// Turns 16 kHz mono Float32 samples into text.
protocol SpeechToText: AnyObject {
    func transcribe(_ samples16k: [Float]) async throws -> String
}

/// Speaks one sentence. Output is 24 kHz mono Float32 with leading silence trimmed.
protocol TextToSpeech: AnyObject {
    func synthesize(_ sentence: String, voice: String) async throws -> [Float]
}

protocol VoiceLoader {
    func load(dir: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> (any SpeechToText, any TextToSpeech)
}

/// Voice activity detection over 4096-sample, 16 kHz chunks.
protocol VoiceActivity: AnyObject {
    func reset()
    func process(_ chunk: [Float]) async throws -> VadEventKind?
}

protocol VadLoader {
    func load(dir: URL) async throws -> any VoiceActivity
}

enum VoiceReadiness: Equatable {
    case notLoaded
    case loading(Double)
    case ready
    case failed(String)
}

/// Drops samples before the first one whose magnitude exceeds `threshold`.
nonisolated func trimLeadingSilence(_ s: [Float], threshold: Float = 0.02) -> [Float] {
    guard let first = s.firstIndex(where: { abs($0) > threshold }) else { return [] }
    return Array(s[first...])
}
