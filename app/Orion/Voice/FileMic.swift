#if DEBUG
import AVFoundation
import Foundation

/// Debug builds only: an AudioInput that "hears" a WAV file (ORION_FAKE_MIC_WAV) instead of the mic.
final class FileMic: AudioInput {
    private let url: URL
    init(url: URL) { self.url = url }

    var permission: MicPermission { .granted }
    func requestPermission() async -> Bool { true }
    func start() throws {}

    func stop() -> [Float] {
        guard let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, let ch = buffer.floatChannelData else { return [] }
        let mono = Array(UnsafeBufferPointer(start: ch[0], count: Int(buffer.frameLength)))
        return TranscriptCleanup.resampleTo16k(mono, from: file.processingFormat.sampleRate)
    }
}
#endif
