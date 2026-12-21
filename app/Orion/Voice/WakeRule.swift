import Foundation

nonisolated enum WakeMatch: Equatable {
    case none
    case bare
    case command(String)
}

/// Pure wake-phrase rule: "Hey Orion" (Parakeet often writes "Hey Ryan").
nonisolated enum WakeRule {
    private static let pattern = try! NSRegularExpression(
        pattern: #"^\s*(?:(?:hey|ok|okay)[\s,.!]*)?(?:orion|ryan)(?=$|[\s,.!?;:])"#,
        options: [.caseInsensitive])

    static func match(_ transcript: String) -> WakeMatch {
        let range = NSRange(transcript.startIndex..., in: transcript)
        guard let m = pattern.firstMatch(in: transcript, range: range),
              let r = Range(m.range, in: transcript) else { return .none }
        let rest = transcript[r.upperBound...]
        guard rest.contains(where: { $0.isLetter || $0.isNumber }) else { return .bare }
        let cleaned = TranscriptCleanup.clean(transcript)
        return cleaned.isEmpty ? .bare : .command(cleaned)
    }
}

/// Every wake-listening tuning constant, in one place.
nonisolated enum WakeTuning {
    static let vadThreshold: Float = 0.7
    static let minSilence: TimeInterval = 0.5
    static let speechPadding: TimeInterval = 0.1
    static let preRollChunks = 1
    static let maxSegmentSamples = 160_000
    static let questionWindow: Duration = .seconds(6)
    static let speechTail: Duration = .milliseconds(500)
    static let chimeDeafen: Duration = .milliseconds(400)
    static let chunk = 4096
}
