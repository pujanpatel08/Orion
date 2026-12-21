import Foundation

/// Lets the speaker exist before the voice models finish loading.
final class DeferredTTS: TextToSpeech {
    struct NotReady: Error {}
    private let models: VoiceModels
    init(models: VoiceModels) { self.models = models }

    func synthesize(_ sentence: String, voice: String) async throws -> [Float] {
        guard let tts = models.tts else { throw NotReady() }
        return try await tts.synthesize(sentence, voice: voice)
    }
}
