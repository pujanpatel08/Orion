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
        input.installTap(onBus: 0, bufferSize: 4096, format: format,
                         block: Self.makeTap(box: box, rate: format.sampleRate))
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

    /// Built outside the main actor: the tap runs on an audio thread, and a closure
    /// formed in a MainActor method would trap on Swift 6's isolation check.
    /// Takes channel 0 only: with voice processing on, that is the processed signal.
    private nonisolated static func makeTap(box: SampleBox, rate: Double) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let ch = buffer.floatChannelData, buffer.frameLength > 0 else { return }
            let mono = Array(UnsafeBufferPointer(start: ch[0], count: Int(buffer.frameLength)))
            box.append(TranscriptCleanup.resampleTo16k(mono, from: rate))
        }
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
