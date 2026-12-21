import AVFoundation
import Foundation

enum MicPermission { case granted, denied, undetermined }

/// Records from the microphone while the owner holds the key or button.
protocol AudioInput: AnyObject {
    var permission: MicPermission { get }
    func requestPermission() async -> Bool
    func start() throws
    /// Stops the engine and returns everything captured as 16 kHz mono Float32.
    func stop() -> [Float]
}

/// Collects tap output from the audio thread.
private nonisolated final class SampleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    func append(_ s: [Float]) { lock.withLock { samples.append(contentsOf: s) } }
    func reset() { lock.withLock { samples.removeAll(keepingCapacity: true) } }
    func take() -> [Float] { lock.withLock { let s = samples; samples = []; return s } }
}

final class MicCapture: AudioInput {
    private let engine = AVAudioEngine()
    private let box = SampleBox()
    private var running = false

    var permission: MicPermission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .notDetermined: .undetermined
        default: .denied
        }
    }

    func requestPermission() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    func start() throws {
        guard !running else { return }
        box.reset()
        let input = engine.inputNode
        try? input.setVoiceProcessingEnabled(true)
        let format = input.outputFormat(forBus: 0)
        let rate = format.sampleRate
        let box = self.box
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            guard let ch = buffer.floatChannelData, buffer.frameLength > 0 else { return }
            let n = Int(buffer.frameLength)
            let channels = Int(buffer.format.channelCount)
            var mono = [Float](repeating: 0, count: n)
            for c in 0..<channels {
                let p = ch[c]
                for i in 0..<n { mono[i] += p[i] }
            }
            if channels > 1 {
                let k = 1 / Float(channels)
                for i in 0..<n { mono[i] *= k }
            }
            box.append(TranscriptCleanup.resampleTo16k(mono, from: rate))
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            try? input.setVoiceProcessingEnabled(false)
            throw error
        }
        running = true
    }

    func stop() -> [Float] {
        guard running else { return [] }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        try? engine.inputNode.setVoiceProcessingEnabled(false)
        running = false
        return box.take()
    }
}
