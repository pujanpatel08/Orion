import AVFoundation
import Foundation

/// Real `AudioOutput`: an `AVAudioEngine` with one player node at 24 kHz mono Float32.
/// The engine stops after a short idle spell: a running output engine makes coreaudiod
/// hold a PreventUserIdleSystemSleep assertion, which would keep the Mac awake.
final class AudioPlayer: AudioOutput {
    static let idleStopDelay: Duration = .seconds(2)

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    private var wired = false
    private var playing = 0
    private var idleStop: Task<Void, Never>?
    /// Called right after the node starts playing a buffer.
    var onPlayStart: (() -> Void)?

    func play(_ samples24k: [Float]) async {
        guard !samples24k.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples24k.count))
        else { return }
        buffer.frameLength = AVAudioFrameCount(samples24k.count)
        samples24k.withUnsafeBufferPointer { src in
            buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples24k.count)
        }
        idleStop?.cancel()
        playing += 1
        defer {
            playing -= 1
            if playing == 0 { scheduleIdleStop() }
        }
        guard await prepare() else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            // Fires when playback finishes, and also when stopNow() stops the node.
            node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in cont.resume() }
            node.play()
            onPlayStart?()
        }
    }

    func stopNow() {
        guard wired else { return }
        node.stop()
    }

    private func scheduleIdleStop() {
        idleStop?.cancel()
        idleStop = Task { [weak self] in
            try? await Task.sleep(for: Self.idleStopDelay)
            guard !Task.isCancelled, let self, self.playing == 0 else { return }
            self.node.stop()
            self.engine.stop()
        }
    }

    /// Starts the engine and waits up to 0.5 s for the output to render. `node.play()`
    /// raises an Objective-C exception ("player did not see an IO cycle") that Swift can't
    /// catch when the output device isn't running, so without a live render clock we stay silent.
    private func prepare() async -> Bool {
        if !wired {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            wired = true
        }
        if !engine.isRunning {
            do { try engine.start() } catch { return false }
        }
        for _ in 0..<50 {
            if Task.isCancelled { return false }
            if engine.outputNode.lastRenderTime?.isSampleTimeValid == true { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}
