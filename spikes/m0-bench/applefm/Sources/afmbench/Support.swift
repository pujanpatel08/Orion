import Foundation
import FoundationModels

let modelID = "apple-fm-ondevice"

// MARK: - Timing

nonisolated func msBetween(_ a: ContinuousClock.Instant, _ b: ContinuousClock.Instant) -> Double {
    let d = a.duration(to: b)
    return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}

nonisolated func ms(since start: ContinuousClock.Instant) -> Double {
    msBetween(start, .now)
}

func median(_ xs: [Double]) -> Double? {
    let s = xs.sorted()
    guard !s.isEmpty else { return nil }
    return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
}

// MARK: - Paths

enum Paths {
    /// spikes/m0-bench, found from this source file's location at build time.
    static let benchRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Sources/afmbench
        .deletingLastPathComponent() // Sources
        .deletingLastPathComponent() // applefm
        .deletingLastPathComponent() // m0-bench

    static var evalDir: URL { benchRoot.appending(path: "eval") }
    static var toolsOut: URL { benchRoot.appending(path: "results/applefm-tools.json") }
    static var chatOut: URL { benchRoot.appending(path: "results/applefm-chat.json") }
}

// MARK: - Errors

func describe(_ error: any Error) -> String {
    let text = "\(String(reflecting: type(of: error))): \(error)"
    return text.count > 600 ? String(text.prefix(600)) + "…" : text
}

// MARK: - Model and machine info for meta

func availabilityString(_ model: SystemLanguageModel) -> String {
    switch model.availability {
    case .available: return "available"
    case .unavailable(let reason): return "unavailable(\(reason))"
    }
}

func modelInfo(_ model: SystemLanguageModel) -> JSON {
    let caps = model.capabilities
    return .object([
        ("id", .string(modelID)),
        ("variant", .string(model.variant.displayName)),
        ("context_size_tokens", .int(model.contextSize)),
        ("capabilities", .object([
            ("tool_calling", .bool(caps.contains(.toolCalling))),
            ("guided_generation", .bool(caps.contains(.guidedGeneration))),
            ("reasoning", .bool(caps.contains(.reasoning))),
            ("vision", .bool(caps.contains(.vision))),
        ])),
        ("availability", .string(availabilityString(model))),
        ("os_version", .string(ProcessInfo.processInfo.operatingSystemVersionString)),
        ("version_note", .string("The API exposes no model version; the OS build above identifies the model.")),
    ])
}

func run(_ path: String, _ args: [String]) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = Pipe()
    do { try p.run() } catch { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

/// Power source from `pmset -g batt`, without the battery's hardware id.
func powerInfo() -> JSON {
    guard let out = run("/usr/bin/pmset", ["-g", "batt"]) else { return .object([("error", .string("pmset failed"))]) }
    var source: String?
    if let r = out.range(of: #"drawing from '([^']+)'"#, options: .regularExpression) {
        source = String(out[r]).replacingOccurrences(of: "drawing from ", with: "").replacingOccurrences(of: "'", with: "")
    }
    var battery: String?
    if let r = out.range(of: #"\d+%;[^;\n]*"#, options: .regularExpression) {
        battery = String(out[r])
    }
    return .object([("source", .str(source)), ("battery", .str(battery))])
}

func machineInfo() -> JSON {
    let hwModel = run("/usr/sbin/sysctl", ["-n", "hw.model"])?.trimmingCharacters(in: .whitespacesAndNewlines)
    return .object([
        ("hw_model", .str(hwModel)),
        ("cpu_cores", .int(ProcessInfo.processInfo.processorCount)),
        ("memory_gb", .num(Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824)),
    ])
}

func isoTimestamp() -> String {
    let f = ISO8601DateFormatter()
    f.timeZone = .current
    f.formatOptions = [.withInternetDateTime]
    return f.string(from: Date())
}

func baseMeta(harness: String, model: SystemLanguageModel) -> [(String, JSON)] {
    [
        ("harness", .string(harness)),
        ("model", modelInfo(model)),
        ("timestamp", .string(isoTimestamp())),
        ("power", powerInfo()),
        ("machine", machineInfo()),
    ]
}

// MARK: - Response details

/// Visible reasoning text length in a response's transcript entries. nil when the framework
/// reports reasoning tokens but exposes no reasoning text (can't be measured).
nonisolated func thinkingChars(_ entries: ArraySlice<Transcript.Entry>, reasoningTokens: Int) -> Int? {
    var chars = 0
    for entry in entries {
        guard case .reasoning(let r) = entry else { continue }
        for segment in r.segments {
            if case .text(let t) = segment { chars += t.content.count }
        }
    }
    if chars == 0, reasoningTokens > 0 { return nil }
    return chars
}

/// The framework reports 0 when it has no count; treat that as unknown.
nonisolated func tokenCount(_ n: Int) -> Int? { n > 0 ? n : nil }

// MARK: - CLI options

struct Options {
    let args: [String]

    func value(_ name: String) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    func int(_ name: String, default d: Int?) -> Int? {
        guard let v = value(name) else { return d }
        guard let n = Int(v) else { fatalError("\(name) needs an integer, got \(v)") }
        return n
    }

    func url(_ name: String, default d: URL) -> URL {
        value(name).map { URL(fileURLWithPath: $0) } ?? d
    }
}
