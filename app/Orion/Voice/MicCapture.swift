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

enum MicError: Error { case busy }

/// Hands-free listening: a continuous 16 kHz mono Float32 stream, never alongside recording.
protocol StreamingAudioInput: AudioInput {
    var isStreaming: Bool { get }
    func startStream() throws -> AsyncStream<[Float]>
    func stopStream()
}

final class MicCapture: StreamingAudioInput {
    private let engine = AVAudioEngine()
    private let box = SampleBox()
    private var running = false
    private var streamContinuation: AsyncStream<[Float]>.Continuation?
    private var configObserver: NSObjectProtocol?

    var isStreaming: Bool { streamContinuation != nil }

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
        guard !isStreaming else { throw MicError.busy }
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

    func startStream() throws -> AsyncStream<[Float]> {
        guard !running else { throw MicError.busy }
        // A second tap on bus 0 is an uncatchable AVAudioEngine exception: end the old stream first.
        if isStreaming { stopStream() }
        let (stream, continuation) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let input = engine.inputNode
        // Voice processing ducks other apps' audio, so the stream never uses it.
        try? input.setVoiceProcessingEnabled(false)
        guard installStreamTap(continuation) else { continuation.finish(); throw NoInputDevice() }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            continuation.finish()
            throw error
        }
        streamContinuation = continuation
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartStream() }
        }
        return stream
    }

    private struct NoInputDevice: Error {}

    /// False when there is no usable input: a tap with a zero-rate or zero-channel format raises an Objective-C exception.
    private func installStreamTap(_ continuation: AsyncStream<[Float]>.Continuation) -> Bool {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return false }
        input.installTap(onBus: 0, bufferSize: 4096, format: format,
                         block: Self.makeStreamTap(continuation: continuation, rate: format.sampleRate))
        return true
    }

    /// The input device changed under a running stream: rebuild the tap on the same stream.
    private func restartStream() {
        guard let continuation = streamContinuation else { return }
        engine.inputNode.removeTap(onBus: 0)
        guard installStreamTap(continuation) else { stopStream(); return }
        engine.prepare()
        do { try engine.start() } catch { stopStream() }
    }

    func stopStream() {
        guard let continuation = streamContinuation else { return }
        if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        continuation.finish()
        streamContinuation = nil
    }

    private nonisolated static func makeStreamTap(
        continuation: AsyncStream<[Float]>.Continuation, rate: Double
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let ch = buffer.floatChannelData, buffer.frameLength > 0 else { return }
            let mono = Array(UnsafeBufferPointer(start: ch[0], count: Int(buffer.frameLength)))
            continuation.yield(TranscriptCleanup.resampleTo16k(mono, from: rate))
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
