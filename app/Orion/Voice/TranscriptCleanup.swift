import Foundation

/// Fixes known speech-to-text slips and prepares audio for the recogniser.
nonisolated enum TranscriptCleanup {
    private static let greeting = try! NSRegularExpression(
        pattern: #"^(\s*)((?:hey|hi|hello|yo|okay|ok)(?:\s+there)?[\s,.!]+)?ryan\b"#, options: [.caseInsensitive])

    /// Trims; at the start only, "Ryan" (optionally after a greeting such as hey, hi or okay) becomes "Orion".
    /// Returns "" when nothing readable was said.
    static func clean(_ s: String) -> String {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(where: { $0.isLetter || $0.isNumber }) else { return "" }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard let m = greeting.firstMatch(in: trimmed, range: range) else { return trimmed }
        let prefix = m.range(at: 2).location == NSNotFound
            ? "" : (Range(m.range(at: 2), in: trimmed).map { String(trimmed[$0]) } ?? "")
        let rest = trimmed[Range(m.range, in: trimmed)!.upperBound...]
        return prefix + "Orion" + rest
    }

    /// Linear-interpolation resample to 16 kHz.
    static func resampleTo16k(_ samples: [Float], from rate: Double) -> [Float] {
        guard !samples.isEmpty, rate > 0 else { return [] }
        if rate == 16_000 { return samples }
        let outCount = Int((Double(samples.count) * 16_000 / rate).rounded())
        guard outCount > 0 else { return [] }
        let step = rate / 16_000
        var out = [Float](repeating: 0, count: outCount)
        for i in 0..<outCount {
            let pos = Double(i) * step
            let lo = min(Int(pos), samples.count - 1)
            let hi = min(lo + 1, samples.count - 1)
            let frac = Float(pos - Double(lo))
            out[i] = samples[lo] * (1 - frac) + samples[hi] * frac
        }
        return out
    }
}
