import FluidAudio
import Foundation

/// Silero VAD from FluidAudio. Downloads `silero-vad-coreml` into `<voice>/vad` on first use.
struct FluidVadLoader: VadLoader {
    func load(dir: URL) async throws -> any VoiceActivity {
        let manager = try await VadManager(
            config: VadConfig(defaultThreshold: WakeTuning.vadThreshold),
            modelDirectory: dir.appending(path: "vad", directoryHint: .isDirectory))
        return FluidVAD(vad: manager)
    }
}

final class FluidVAD: VoiceActivity {
    static let segmentation = VadSegmentationConfig(
        minSilenceDuration: WakeTuning.minSilence, speechPadding: WakeTuning.speechPadding)

    private let vad: VadManager
    private var state = VadStreamState.initial()

    init(vad: VadManager) { self.vad = vad }

    func reset() { state = VadStreamState.initial() }

    func process(_ chunk: [Float]) async throws -> VadEventKind? {
        let result = try await vad.processStreamingChunk(chunk, state: state, config: Self.segmentation)
        state = result.state
        switch result.event?.kind {
        case .speechStart: return .speechStart
        case .speechEnd: return .speechEnd
        case nil: return nil
        }
    }
}
