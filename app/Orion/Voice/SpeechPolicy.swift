import Foundation

/// When Orion reads its replies aloud.
enum SpeakReplies: String {
    case voiceTurns, always, never

    static let key = "speakReplies"

    static func current(_ d: UserDefaults = .standard) -> SpeakReplies {
        d.string(forKey: key).flatMap(SpeakReplies.init(rawValue:)) ?? .voiceTurns
    }
}

enum SpeechPolicy {
    /// `hour`: a command the owner scheduled earlier answers in text only at night, like Orion's other alerts.
    static func shouldSpeak(origin: ChatStore.TurnOrigin, setting: SpeakReplies, hour: Int = 12) -> Bool {
        if origin == .scheduled, !(8..<23).contains(hour) { return false }
        return switch setting {
        case .always: true
        case .never: false
        case .voiceTurns: origin != .typed
        }
    }
}

/// Splits streamed reply text into sentences for the speaker.
struct SentenceBuffer {
    private var pending = ""

    /// Adds text; returns the sentences completed so far.
    mutating func add(_ text: String) -> [String] {
        pending += text
        var out: [String] = []
        var start = pending.startIndex
        var i = pending.startIndex
        while i < pending.endIndex {
            let c = pending[i]
            let next = pending.index(after: i)
            let ends = c == "\n" || ((c == "." || c == "!" || c == "?") && next < pending.endIndex && pending[next].isWhitespace)
            if ends {
                out.append(String(pending[start..<next]))
                start = next
            }
            i = next
        }
        pending = String(pending[start...])
        // The brain sends whole sentences, so a delta ending a sentence is spoken now,
        // not held until the next one arrives.
        let tail = pending.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = tail.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’)")).last, ".!?".contains(last) {
            out.append(tail)
            pending = ""
        }
        return out
    }

    mutating func flush() -> String? {
        defer { pending = "" }
        let t = pending.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
