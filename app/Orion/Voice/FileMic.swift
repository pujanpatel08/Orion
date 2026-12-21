#if DEBUG
import AVFoundation
import Foundation

/// Debug builds only: an AudioInput that "hears" a WAV file (ORION_FAKE_MIC_WAV) instead of the mic.
final class FileMic: StreamingAudioInput {
    private let url: URL
    init(url: URL) { self.url = url }

    private var queue: [Float] = []
    private var task: Task<Void, Never>?
    private var noiseState: UInt32 = 12345
    var isStreaming: Bool { task != nil }

    /// Queues a WAV (default: the ORION_FAKE_MIC_WAV path) to be "heard" by the stream.
    func feed(_ url: URL? = nil) {
        let target = url ?? URL(fileURLWithPath: ProcessInfo.processInfo.environment["ORION_FAKE_MIC_WAV"] ?? "")
        queue.append(contentsOf: Self.samples(of: target))
    }

    func startStream() throws -> AsyncStream<[Float]> {
        task?.cancel()
        let (stream, continuation) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .bufferingNewest(64))
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(256))
                guard !Task.isCancelled, let self else { break }
                continuation.yield(self.nextChunk())
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in }
        streamContinuation = continuation
        return stream
    }

    private var streamContinuation: AsyncStream<[Float]>.Continuation?

    func stopStream() {
        task?.cancel()
        task = nil
        streamContinuation?.finish()
        streamContinuation = nil
    }

    private func nextChunk() -> [Float] {
        let n = WakeTuning.chunk
        if !queue.isEmpty {
            let take = min(n, queue.count)
            var chunk = Array(queue.prefix(take))
            queue.removeFirst(take)
            if chunk.count < n { chunk.append(contentsOf: noise(n - chunk.count)) }
            return chunk
        }
        return noise(n)
    }

    private func noise(_ n: Int) -> [Float] {
        (0..<n).map { _ in
            noiseState = noiseState &* 1_664_525 &+ 1_013_904_223
            return (Float(noiseState >> 8) / Float(1 << 24) * 2 - 1) * 0.002
        }
    }

    var permission: MicPermission { .granted }
    func requestPermission() async -> Bool { true }
    func start() throws {}

    func stop() -> [Float] { Self.samples(of: url) }

    private static func samples(of url: URL) -> [Float] {
        guard let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, let ch = buffer.floatChannelData else { return [] }
        let mono = Array(UnsafeBufferPointer(start: ch[0], count: Int(buffer.frameLength)))
        return TranscriptCleanup.resampleTo16k(mono, from: file.processingFormat.sampleRate)
    }
}
#endif
