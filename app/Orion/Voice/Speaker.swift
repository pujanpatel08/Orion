import Foundation

/// Plays 24 kHz mono Float32 samples.
protocol AudioOutput: AnyObject {
    /// Returns when the samples have finished playing, or `stopNow()` cut them off.
    func play(_ samples24k: [Float]) async
    func stopNow()
}

/// Speaks sentences strictly in order, synthesising the next one while the current one plays.
@Observable
final class Speaker {
    var voice: String
    private(set) var isSpeaking = false

    /// Everything queued was spoken to the end (not called after `stop()`).
    @ObservationIgnored var onFinished: (() -> Void)?

    /// Optional online voice, asked only for sentences marked `cloudOK`. Nil, or no answer, means the Mac voice.
    @ObservationIgnored var cloud: (any CloudSpeech)?

    @ObservationIgnored private let tts: any TextToSpeech
    @ObservationIgnored private let output: any AudioOutput
    /// Bumped by `stop()`; work from an older generation is discarded.
    @ObservationIgnored private(set) var generation = 0
    @ObservationIgnored private var queue: [Task<[Float]?, Never>] = []
    @ObservationIgnored private var lastSynthesis: Task<[Float]?, Never>?
    @ObservationIgnored private var runner: Task<Void, Never>?

    init(tts: any TextToSpeech, output: any AudioOutput, voice: String = "en_gb_Hugh") {
        self.tts = tts
        self.output = output
        self.voice = voice
    }

    /// `cloudOK` is false unless the caller knows the text holds nothing private.
    func enqueue(_ sentence: String, cloudOK: Bool = false) {
        let text = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let gen = generation
        let previous = lastSynthesis
        let voice = self.voice
        let cloud = cloudOK ? self.cloud : nil
        // Synthesis runs one sentence at a time, in order, ahead of playback.
        let task = Task { [tts] () -> [Float]? in
            _ = await previous?.value
            guard !Task.isCancelled else { return nil }
            if let cloud, let samples = await cloud.samples(text) { return gen == generation ? samples : nil }
            guard !Task.isCancelled else { return nil }
            let samples = try? await tts.synthesize(text, voice: voice)
            return gen == generation ? samples : nil
        }
        lastSynthesis = task
        queue.append(task)
        isSpeaking = true
        if runner == nil { startRunner() }
    }

    func stop() {
        generation += 1
        queue.forEach { $0.cancel() }
        queue.removeAll()
        lastSynthesis = nil
        runner?.cancel()
        runner = nil
        isSpeaking = false
        output.stopNow()
    }

    private func startRunner() {
        let gen = generation
        runner = Task { [weak self] in
            while let self, gen == self.generation, let next = self.queue.first {
                let samples = await next.value
                guard gen == self.generation else { return }
                self.queue.removeFirst()
                if let samples, !samples.isEmpty { await self.output.play(samples) }
            }
            guard let self, gen == self.generation else { return }
            self.runner = nil
            self.isSpeaking = false
            self.onFinished?()
        }
    }
}
