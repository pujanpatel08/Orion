import Foundation
import Testing
@testable import Orion

struct WakeSegmentsTests {
    @Test func chunkBufferEmitsWholeChunks() {
        var b = ChunkBuffer()
        #expect(b.add([Float](repeating: 0, count: 3000)).isEmpty)
        let out = b.add([Float](repeating: 1, count: 6000))
        #expect(out.count == 2 && out.allSatisfy { $0.count == 4096 })
        #expect(b.add([Float](repeating: 0, count: 808)).count == 0)
    }
    @Test func segmentIncludesPreRollAndEndsOnSpeechEnd() {
        var c = SegmentCollector()
        let a = [Float](repeating: 0.1, count: 4096), s = [Float](repeating: 0.5, count: 4096)
        #expect(c.add(a, event: nil) == nil)
        #expect(c.add(s, event: .speechStart) == nil && c.inSegment)
        #expect(c.add(s, event: nil) == nil)
        let seg = c.add(s, event: .speechEnd)
        #expect(seg?.count == 4 * 4096 && seg?.first == 0.1 && !c.inSegment)
    }
    @Test func longSegmentIsCutAtTenSecondsAndTheRestSkipped() {
        var c = SegmentCollector(); let s = [Float](repeating: 0.5, count: 4096)
        _ = c.add(s, event: .speechStart)
        var got: [Float]? = nil
        for _ in 0..<45 where got == nil { got = c.add(s, event: nil) }
        #expect(got?.count == 160_000)
        #expect(c.add(s, event: nil) == nil && c.add(s, event: .speechEnd) == nil && !c.inSegment)
        _ = c.add(s, event: .speechStart)
        #expect(c.add(s, event: .speechEnd)?.isEmpty == false)
    }
}
