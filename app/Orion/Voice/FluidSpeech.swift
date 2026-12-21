import FluidAudio
import Foundation

/// Thin adapters over FluidAudio: Parakeet Ultra (ASR) and Phonon 31m (TTS).
struct FluidLoader: VoiceLoader {
    func load(dir: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> (any SpeechToText, any TextToSpeech) {
        let report: @Sendable (DownloadProgress) -> Void = { progress($0.fractionCompleted * 0.5) }
        let models = try await AsrModels.downloadAndLoad(
            to: dir.appending(path: "asr", directoryHint: .isDirectory), version: .ultra, progressHandler: report)
        let asr = AsrManager()
        try await asr.loadModels(models)
        progress(0.5)
        let tts = PocketTtsSmallManager(model: .phonon31m)
        try await tts.initialize(
            directory: dir.appending(path: "tts", directoryHint: .isDirectory),
            progressHandler: { progress(0.5 + $0.fractionCompleted * 0.5) })
        progress(1)
        return (FluidSTT(asr: asr), FluidTTS(tts: tts))
    }
}

final class FluidSTT: SpeechToText {
    private let asr: AsrManager
    init(asr: AsrManager) { self.asr = asr }

    func transcribe(_ samples16k: [Float]) async throws -> String {
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(samples16k, decoderState: &state)
        return result.text
    }
}

final class FluidTTS: TextToSpeech {
    private let tts: PocketTtsSmallManager
    init(tts: PocketTtsSmallManager) { self.tts = tts }

    func synthesize(_ sentence: String, voice: String) async throws -> [Float] {
        trimLeadingSilence(try await tts.synthesizeSamples(text: sentence, voice: voice))
    }
}
