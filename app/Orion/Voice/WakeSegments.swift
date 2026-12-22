import Foundation

nonisolated enum VadEventKind: Equatable {
    case speechStart
    case speechEnd
}

/// Regroups arbitrary-size sample buffers into whole VAD chunks.
nonisolated struct ChunkBuffer {
    private var pending: [Float] = []

    mutating func add(_ s: [Float]) -> [[Float]] {
        pending.append(contentsOf: s)
        var out: [[Float]] = []
        var start = 0
        while pending.count - start >= WakeTuning.chunk {
            out.append(Array(pending[start..<(start + WakeTuning.chunk)]))
            start += WakeTuning.chunk
        }
        if start > 0 { pending.removeFirst(start) }
        return out
    }

    mutating func reset() { pending.removeAll(keepingCapacity: true) }
}

/// Cuts speech segments out of VAD-tagged chunks.
nonisolated struct SegmentCollector {
    private var preRoll: [[Float]] = []
    private var segment: [Float] = []
    /// The speech collected so far, while in a segment.
    var current: [Float] { inSegment ? segment : [] }
    private(set) var segmentId = 0
    private var skipping = false
    private(set) var inSegment = false

    mutating func add(_ chunk: [Float], event: VadEventKind?) -> [Float]? {
        if skipping {
            if event == .speechEnd { skipping = false }
            return nil
        }
        if !inSegment {
            guard event == .speechStart else {
                preRoll.append(chunk)
                if preRoll.count > WakeTuning.preRollChunks { preRoll.removeFirst() }
                return nil
            }
            segment = preRoll.flatMap { $0 }
            preRoll.removeAll()
            inSegment = true
            segmentId += 1
            segment.append(contentsOf: chunk)
        } else {
            segment.append(contentsOf: chunk)
        }
        if event == .speechEnd && segment.count < WakeTuning.maxSegmentSamples {
            return finish()
        }
        if segment.count >= WakeTuning.maxSegmentSamples {
            let out = Array(segment.prefix(WakeTuning.maxSegmentSamples))
            segment.removeAll()
            inSegment = false
            skipping = event != .speechEnd
            return out
        }
        return nil
    }

    private mutating func finish() -> [Float] {
        let out = segment
        segment.removeAll()
        inSegment = false
        return out
    }

    mutating func reset() {
        preRoll.removeAll(); segment.removeAll(); inSegment = false; skipping = false
    }
}
