import Foundation

/// Text normalization applied identically to reference and hypothesis before WER:
/// lowercase; "a.m."/"p.m." -> "am"/"pm"; "%" -> " percent"; hyphens/slashes -> space;
/// apostrophes removed ("what's" -> "whats"); other punctuation removed;
/// digits spelled out ("25" -> "twenty five", "3rd" -> "third", "7am" -> "seven am",
/// "3:30" -> "three thirty", "7:00" -> "seven"); a few spoken-form variants unified (okay -> ok).
func normalizeForWER(_ text: String) -> [String] {
    var s = text.lowercased()
    s = s.replacingOccurrences(of: #"\b([ap])\.m\.?"#, with: "$1m", options: .regularExpression)
    s = s.replacingOccurrences(of: "%", with: " percent")
    s = s.replacingOccurrences(of: #"[-–—/]"#, with: " ", options: .regularExpression)
    s = s.replacingOccurrences(of: #"['’]"#, with: "", options: .regularExpression)
    // "3:30" -> "3 30"
    s = s.replacingOccurrences(of: #"(\d+):00\b"#, with: "$1", options: .regularExpression)
    s = s.replacingOccurrences(of: #"(\d+):(\d\d)"#, with: "$1 $2", options: .regularExpression)
    // split digits from letters: "7am" -> "7 am" but keep ordinals ("3rd")
    s = s.replacingOccurrences(of: #"(\d+)(am|pm)\b"#, with: "$1 $2", options: .regularExpression)
    s = s.replacingOccurrences(of: #"[^a-z0-9 ]"#, with: " ", options: .regularExpression)
    var out: [String] = []
    for tok in s.split(separator: " ").map(String.init) {
        if let words = spellNumberToken(tok) { out.append(contentsOf: words) } else { out.append(tok) }
    }
    let variants = ["okay": "ok", "alright": "all right"]
    return out.flatMap { (variants[$0] ?? $0).split(separator: " ").map(String.init) }
}

private let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
    "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
private let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
private let ordinalIrregular = ["one": "first", "two": "second", "three": "third", "five": "fifth",
    "eight": "eighth", "nine": "ninth", "twelve": "twelfth"]

private func cardinal(_ n: Int) -> [String] {
    if n < 20 { return [ones[n]] }
    if n < 100 { return [tens[n / 10]] + (n % 10 == 0 ? [] : [ones[n % 10]]) }
    if n < 1000 { return [ones[n / 100], "hundred"] + (n % 100 == 0 ? [] : cardinal(n % 100)) }
    if n < 1_000_000 { return cardinal(n / 1000) + ["thousand"] + (n % 1000 == 0 ? [] : cardinal(n % 1000)) }
    return String(n).map { ones[Int(String($0))!] }
}

private func spellNumberToken(_ tok: String) -> [String]? {
    if let n = Int(tok) { return cardinal(n) }
    if let m = tok.wholeMatch(of: #/(\d+)(st|nd|rd|th)/#), let n = Int(m.1) {
        var w = cardinal(n)
        let last = w.removeLast()
        let ord: String
        if let irr = ordinalIrregular[last] { ord = irr }
        else if last.hasSuffix("y") { ord = String(last.dropLast()) + "ieth" }
        else { ord = last + "th" }
        return w + [ord]
    }
    return nil
}

/// Word-level edit distance (substitutions + deletions + insertions).
func wordErrors(ref: [String], hyp: [String]) -> Int {
    if ref.isEmpty { return hyp.count }
    if hyp.isEmpty { return ref.count }
    var prev = Array(0...hyp.count)
    var cur = [Int](repeating: 0, count: hyp.count + 1)
    for i in 1...ref.count {
        cur[0] = i
        for j in 1...hyp.count {
            cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (ref[i - 1] == hyp[j - 1] ? 0 : 1))
        }
        swap(&prev, &cur)
    }
    return prev[hyp.count]
}

/// Per-utterance WER record.
func werRecord(ref: String, hyp: String) -> [String: Any] {
    let r = normalizeForWER(ref), h = normalizeForWER(hyp)
    let e = wordErrors(ref: r, hyp: h)
    return ["ref_words": r.count, "errors": e, "wer": r.isEmpty ? NSNull() : r3(Double(e) / Double(r.count)),
            "ref_norm": r.joined(separator: " "), "hyp_norm": h.joined(separator: " ")]
}

/// Corpus WER = total errors / total reference words.
func corpusWER(_ recs: [[String: Any]]) -> Double? {
    let words = recs.reduce(0) { $0 + ($1["ref_words"] as? Int ?? 0) }
    let errs = recs.reduce(0) { $0 + ($1["errors"] as? Int ?? 0) }
    return words == 0 ? nil : r3(Double(errs) / Double(words))
}

/// `voicebench selftest`: checks the WER normalizer and stats helpers (no models needed).
func selfTest() -> Bool {
    let cases: [(String, String)] = [
        ("add gym tomorrow at 7am for an hour", "add gym tomorrow at seven am for an hour"),
        ("Add gym tomorrow at 7:00 A.M. for an hour.", "add gym tomorrow at seven am for an hour"),
        ("set a timer for 25 minutes", "set a timer for twenty five minutes"),
        ("Set a timer for twenty-five minutes.", "set a timer for twenty five minutes"),
        ("my sister's birthday is march 3rd, don't forget that", "my sisters birthday is march third dont forget that"),
        ("what's 15% of 84", "whats fifteen percent of eighty four"),
        ("schedule it thursday 3:30 to 5", "schedule it thursday three thirty to five"),
        ("okay Orion, set a timer", "ok orion set a timer"),
        ("the 21st and 112th", "the twenty first and one hundred twelfth"),
    ]
    var ok = true
    for (input, want) in cases {
        let got = normalizeForWER(input).joined(separator: " ")
        if got != want { ok = false; print("FAIL normalize(\(input)) = '\(got)', want '\(want)'") }
    }
    let e = wordErrors(ref: ["a", "b", "c"], hyp: ["a", "x", "c", "d"])
    if e != 2 { ok = false; print("FAIL wordErrors = \(e), want 2") }
    let st = stats([5, 1, 3, 2, 4])
    if (st["median"] as? Double) != 3 || (st["p95"] as? Double) != 5 { ok = false; print("FAIL stats \(st)") }
    print(ok ? "selftest ok (\(cases.count) normalizer cases, edit distance, stats)" : "selftest FAILED")
    return ok
}
