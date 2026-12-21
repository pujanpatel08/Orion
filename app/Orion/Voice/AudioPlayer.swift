import AVFoundation
import Foundation

/// Real `AudioOutput`: an `AVAudioEngine` with one player node at 24 kHz mono Float32.
final class AudioPlayer: AudioOutput {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    private var wired = false

    func play(_ samples24k: [Float]) async {
        guard !samples24k.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples24k.count))
        else { return }
        buffer.frameLength = AVAudioFrameCount(samples24k.count)
        samples24k.withUnsafeBufferPointer { src in
            buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples24k.count)
        }
        guard prepare() else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            // Fires when playback finishes, and also when stopNow() stops the node.
            node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in cont.resume() }
            node.play()
        }
    }

    func stopNow() {
        guard wired else { return }
        node.stop()
    }

    private func prepare() -> Bool {
        if !wired {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            wired = true
        }
        if !engine.isRunning {
            do { try engine.start() } catch { return false }
        }
        return true
    }
}
