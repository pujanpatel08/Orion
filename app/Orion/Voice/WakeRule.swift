import Foundation

nonisolated enum WakeMatch: Equatable {
    case none
    case bare
    case command(String)
}

/// Pure wake-phrase rule. Wakes on Orion's name when it is addressed:
/// - at the start, optionally after greetings or fillers ("Hey Orion", "um, hi Orion", "Orion, ...");
/// - after a greeting anywhere in the sentence ("so hey Orion, ...");
/// - at the end, set off by a comma ("what time is it, Orion?").
/// Parakeet often writes the name as Ryan, Orian, Oreon or O'Ryan. "Ryan" alone only counts
/// at the start or right after a greeting, so talk about a person named Ryan stays quiet.
nonisolated enum WakeRule {
    private static let greet = #"(?:hey|hi|hello|yo|ok|okay|excuse\s+me)(?:\s+there)?"#
    private static let filler = #"(?:um|uh|oh|so|well)"#
    private static let name = #"(?:orion|orian|oreon|o'?ryan|ryan)"#
    private static let orionOnly = #"(?:orion|orian|oreon|o'?ryan)"#
    private static let end = #"(?=$|[\s,.!?;:])"#

    private static let atStart = try! NSRegularExpression(
        pattern: #"^\s*(?:(?:"# + filler + "|" + greet + #")[\s,.!]*){0,3}"# + name + end,
        options: [.caseInsensitive])
    private static let afterGreeting = try! NSRegularExpression(
        pattern: #"\b"# + greet + #"[\s,.!]+"# + name + end, options: [.caseInsensitive])
    private static let atEnd = try! NSRegularExpression(
        pattern: #"[\p{L}\p{N}][^,]*,\s*"# + orionOnly + #"[\s.!?]*$"#, options: [.caseInsensitive])

    static func match(_ transcript: String) -> WakeMatch {
        let range = NSRange(transcript.startIndex..., in: transcript)
        if let m = atStart.firstMatch(in: transcript, range: range)
                ?? afterGreeting.firstMatch(in: transcript, range: range),
           let r = Range(m.range, in: transcript) {
            let rest = transcript[r.upperBound...]
            return rest.contains(where: { $0.isLetter || $0.isNumber }) ? command(transcript) : .bare
        }
        return atEnd.firstMatch(in: transcript, range: range) != nil ? command(transcript) : .none
    }

    private static func command(_ transcript: String) -> WakeMatch {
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
