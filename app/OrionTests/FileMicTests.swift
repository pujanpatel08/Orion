#if DEBUG
import AVFoundation
import Foundation
import Testing
@testable import Orion

@MainActor
struct FileMicTests {
    private func writeWav(_ value: Float, count: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "filemic-\(UUID().uuidString).wav")
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        for i in 0..<count { buffer.floatChannelData![0][i] = value }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
        return url
    }

    @Test func fileMicStreamsNoiseThenTheFedWav() async throws {
        let url = try writeWav(0.5, count: 8192)
        let mic = FileMic(url: url)
        let stream = try mic.startStream()
        #expect(mic.isStreaming)
        var it = stream.makeAsyncIterator()
        var chunks: [[Float]] = []
        let first = await it.next(); chunks.append(try #require(first))
        mic.feed(url)
        for _ in 0..<3 { let c = await it.next(); chunks.append(try #require(c)) }
        mic.stopStream()
        #expect(chunks.allSatisfy { $0.count == 4096 })
        #expect(chunks[0].map { abs($0) }.max()! <= 0.002)
        #expect(chunks[3].map { abs($0) }.max()! <= 0.002)
        #expect(chunks[1].allSatisfy { abs($0 - 0.5) < 0.01 })
        #expect(chunks[2].allSatisfy { abs($0 - 0.5) < 0.01 })
    }

    @Test func stopStreamFinishesTheSequence() async throws {
        let mic = FileMic(url: URL(fileURLWithPath: "/dev/null"))
        let stream = try mic.startStream()
        let done = Task { for await _ in stream {} ; return true }
        mic.stopStream()
        let result = await withTaskGroup(of: Bool.self) { g in
            g.addTask { await done.value }
            // Long, because tests that compile AppleScript hold the main actor for over a second.
            g.addTask { try? await Task.sleep(for: .seconds(20)); return false }
            let r = await g.next()!; g.cancelAll(); return r
        }
        #expect(result)
        #expect(!mic.isStreaming)
    }
}
#endif
