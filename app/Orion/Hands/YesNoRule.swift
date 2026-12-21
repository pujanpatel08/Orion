import Foundation

enum YesNo { case yes, no }

/// Reads a held-key answer to an action card. The whole utterance must be an answer: "yes",
/// "yeah do it", "no thanks". Anything with more in it ("yes but change the time") is not one.
nonisolated enum YesNoRule {
    private static let yesPhrases: [[String]] = [
        ["yes"], ["yeah"], ["yep"], ["sure"], ["do", "it"], ["go", "ahead"], ["run", "it"], ["yes", "please"],
    ]
    private static let noPhrases: [[String]] = [
        ["no"], ["nope"], ["cancel"], ["don't"], ["do", "not"], ["stop"], ["no", "thanks"], ["no", "thank", "you"],
    ]

    static func match(_ s: String) -> YesNo? {
        var words = tokens(s)
        // An optional "Orion" at either end.
        if words.first == "orion" { words.removeFirst() }
        if words.last == "orion" { words.removeLast() }
        guard !words.isEmpty else { return nil }
        if covers(words, by: yesPhrases) { return .yes }
        if covers(words, by: noPhrases) { return .no }
        return nil
    }

    private static func tokens(_ s: String) -> [String] {
        let folded = s.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        return folded.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "'") }).map(String.init)
    }

    /// True when the words split exactly into phrases from the list.
    private static func covers(_ words: [String], by phrases: [[String]]) -> Bool {
        var ok = [Bool](repeating: false, count: words.count + 1)
        ok[0] = true
        for i in 0..<words.count where ok[i] {
            for p in phrases where i + p.count <= words.count && Array(words[i..<(i + p.count)]) == p { ok[i + p.count] = true }
        }
        return ok[words.count]
    }
}
