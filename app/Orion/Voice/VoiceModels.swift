import Foundation
import Observation

/// Owns the speech models: downloads once, loads once, reports progress.
@Observable
final class VoiceModels {
    private(set) var readiness: VoiceReadiness = .notLoaded
    private(set) var stt: (any SpeechToText)?
    private(set) var tts: (any TextToSpeech)?
    private(set) var vad: (any VoiceActivity)?
    private(set) var vadReadiness: VoiceReadiness = .notLoaded

    @ObservationIgnored private let dir: URL
    @ObservationIgnored private let loader: any VoiceLoader
    @ObservationIgnored private let vadLoader: any VadLoader
    @ObservationIgnored private var inFlight: Task<Void, Never>?
    @ObservationIgnored private var vadInFlight: Task<Void, Never>?

    init(dir: URL, loader: any VoiceLoader, vadLoader: any VadLoader = FluidVadLoader()) {
        self.dir = dir
        self.loader = loader
        self.vadLoader = vadLoader
    }

    /// Loads the voice-activity model. Only wake listening calls this; `warm()` never does.
    /// Idempotent like `warm()`: concurrent calls load once, a failure can be retried.
    func warmVad() async {
        if vadReadiness == .ready { return }
        if let vadInFlight { await vadInFlight.value; return }
        let task = Task { @MainActor in
            self.vadReadiness = .loading(0)
            do {
                self.vad = try await self.vadLoader.load(dir: self.dir)
                self.vadReadiness = .ready
            } catch {
                let text = error.localizedDescription
                self.vadReadiness = .failed(text.isEmpty ? "Wake listening failed to load." : text)
            }
            self.vadInFlight = nil
        }
        vadInFlight = task
        await task.value
    }

    /// Idempotent: concurrent or repeated calls load once. A failed load can be retried.
    func warm() async {
        if readiness == .ready { return }
        if let inFlight { await inFlight.value; return }
        let task = Task { @MainActor in
            self.readiness = .loading(0)
            do {
                let (s, t) = try await self.loader.load(dir: self.dir) { [weak self] p in
                    Task { @MainActor in
                        guard let self, case .loading = self.readiness else { return }
                        self.readiness = .loading(min(max(p, 0), 1))
                    }
                }
                self.stt = s
                self.tts = t
                self.readiness = .ready
            } catch {
                let text = error.localizedDescription
                self.readiness = .failed(text.isEmpty ? "Voice models failed to load." : text)
            }
            self.inFlight = nil
        }
        inFlight = task
        await task.value
    }
}
