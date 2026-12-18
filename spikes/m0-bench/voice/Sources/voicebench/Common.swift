import AVFoundation
import Darwin
import Foundation

// MARK: - Time

/// Monotonic nanoseconds (CLOCK_UPTIME_RAW: does not advance while the Mac sleeps).
func nowNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
func msSince(_ start: UInt64, _ end: UInt64 = nowNs()) -> Double { Double(end &- start) / 1_000_000 }

func isoNow() -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    f.timeZone = TimeZone.current
    return f.string(from: Date())
}

// MARK: - Stats

func r3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }

/// Summary of a sample. p95 uses the nearest-rank method (with n < 20 it is the max).
func stats(_ xs: [Double]) -> [String: Any] {
    guard !xs.isEmpty else { return ["n": 0] }
    let s = xs.sorted()
    func nearestRank(_ p: Double) -> Double { s[max(0, min(s.count - 1, Int((p * Double(s.count)).rounded(.up)) - 1))] }
    let median = s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    return [
        "n": s.count, "median": r3(median), "p95": r3(nearestRank(0.95)),
        "mean": r3(s.reduce(0, +) / Double(s.count)), "min": r3(s.first!), "max": r3(s.last!),
    ]
}

// MARK: - Memory (mach task_info)

func memorySnapshot(_ label: String) -> [String: Any] {
    var basic = mach_task_basic_info()
    var basicCount = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let kr1 = withUnsafeMutablePointer(to: &basic) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(basicCount)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &basicCount)
        }
    }
    var vm = task_vm_info_data_t()
    var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr2 = withUnsafeMutablePointer(to: &vm) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount)
        }
    }
    func mb(_ b: UInt64) -> Double { r3(Double(b) / 1_048_576) }
    return [
        "label": label,
        "resident_mb": kr1 == KERN_SUCCESS ? mb(basic.resident_size) : NSNull(),
        "resident_max_mb": kr1 == KERN_SUCCESS ? mb(basic.resident_size_max) : NSNull(),
        "phys_footprint_mb": kr2 == KERN_SUCCESS ? mb(UInt64(vm.phys_footprint)) : NSNull(),
    ]
}

// MARK: - Shell

@discardableResult
func shell(_ cmd: String) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", cmd]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = Pipe()
    do { try p.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// `pmset -g batt` without the battery's hardware id.
func powerSource() -> [String: Any] {
    let raw = shell("pmset -g batt")
    let lines = raw.split(separator: "\n").map(String.init)
    let source = lines.first.flatMap { l -> String? in
        guard let a = l.firstIndex(of: "'"), let b = l.lastIndex(of: "'"), a < b else { return nil }
        return String(l[l.index(after: a)..<b])
    }
    let battery = lines.dropFirst().first.map {
        $0.replacingOccurrences(of: #"\(id=\d+\)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
    return ["source": source ?? NSNull(), "battery": battery ?? NSNull()]
}

func machineInfo() -> [String: Any] {
    [
        "hw_model": shell("sysctl -n hw.model"),
        "cpu": shell("sysctl -n machdep.cpu.brand_string"),
        "ncpu": Int(shell("sysctl -n hw.ncpu")) ?? NSNull(),
        "memsize_gb": (Double(shell("sysctl -n hw.memsize")) ?? 0) / 1_073_741_824,
        "os": shell("sw_vers -productVersion") + " (" + shell("sw_vers -buildVersion") + ")",
    ]
}

/// Machine state for run_all.sh: time, power, memory pressure, top 5 CPU processes (names only).
func machineState() -> [String: Any] {
    let top = shell("ps -Ao pcpu,pmem,comm -r | head -6 | tail -5")
        .split(separator: "\n").map { line -> String in
            // keep "%cpu %mem basename" so no user paths land in the results
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
            guard parts.count == 3 else { return String(line) }
            return "\(parts[0]) \(parts[1]) \((parts[2] as NSString).lastPathComponent)"
        }
    return [
        "time": isoNow(),
        "power": powerSource(),
        "pmset_batt": shell("pmset -g batt | sed -E 's/\\(id=[0-9]+\\)//'"),
        "memory_pressure": shell("memory_pressure | grep -i 'System-wide memory free percentage'"),
        "top5_cpu (%cpu %mem name)": top,
        "ollama_loaded_models": ollamaLoaded(),
    ]
}

/// Names of models Ollama currently holds in memory (they compete for RAM and the GPU).
func ollamaLoaded() -> Any {
    let raw = shell("curl -s --max-time 2 http://127.0.0.1:11434/api/ps")
    guard let d = raw.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
        let models = j["models"] as? [[String: Any]]
    else { return "unknown (ollama not reachable)" }
    return models.compactMap { $0["name"] as? String }
}

// MARK: - Model cache accounting (to flag loads that included a download)

let fluidAudioCacheRoots: [URL] = [
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FluidAudio"),
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/fluidaudio"),
]

func cacheBytes() -> Int64 {
    var total: Int64 = 0
    for root in fluidAudioCacheRoots {
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { continue }
        for case let url as URL in e {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }
    return total
}

/// Times a model load and reports whether it pulled bytes into FluidAudio's model cache.
func timedLoad(_ label: String, _ body: () async throws -> Void) async throws -> [String: Any] {
    let before = cacheBytes()
    let t0 = nowNs()
    try await body()
    let ms = msSince(t0)
    let grew = cacheBytes() - before
    log("\(label): \(String(format: "%.0f", ms)) ms\(grew > 0 ? " (downloaded \(grew / 1_048_576) MB)" : "")")
    return [
        "label": label, "ms": r3(ms), "included_download": grew > 0,
        "downloaded_mb": r3(Double(grew) / 1_048_576),
    ]
}

// MARK: - Audio I/O

/// Reads a WAV as 16 kHz mono Float32 (our test files already are; anything else is rejected).
func loadWav16kMono(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let fmt = file.processingFormat
    guard fmt.sampleRate == 16000, fmt.channelCount == 1 else {
        throw BenchError("\(url.lastPathComponent): expected 16 kHz mono, got \(fmt.sampleRate) Hz x\(fmt.channelCount)")
    }
    guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(file.length)) else {
        throw BenchError("buffer alloc failed")
    }
    try file.read(into: buf)
    return Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))
}

let format16k = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!

func pcmBuffer(_ samples: ArraySlice<Float>) -> AVAudioPCMBuffer {
    let buf = AVAudioPCMBuffer(pcmFormat: format16k, frameCapacity: AVAudioFrameCount(samples.count))!
    buf.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { src in
        buf.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
    }
    return buf
}

/// 16-bit PCM mono WAV.
func writeWav(_ samples: [Float], sampleRate: Int, to url: URL) throws {
    var d = Data()
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    let dataBytes = UInt32(samples.count * 2)
    d.append(contentsOf: Array("RIFF".utf8)); u32(36 + dataBytes); d.append(contentsOf: Array("WAVE".utf8))
    d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(sampleRate))
    u32(UInt32(sampleRate * 2)); u16(2); u16(16)
    d.append(contentsOf: Array("data".utf8)); u32(dataBytes)
    for s in samples {
        let v = Int16(max(-1, min(1, s)) * 32767)
        u16(UInt16(bitPattern: v))
    }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try d.write(to: url)
}

// MARK: - Test set

struct Utterance {
    let id: String
    let ref: String
    let orion: Bool
    let sayVoice: String
    let file: URL
    let durationS: Double
}

func loadManifest(audioDir: URL) throws -> [Utterance] {
    let url = audioDir.appendingPathComponent("manifest.json")
    guard let data = FileManager.default.contents(atPath: url.path),
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        let items = obj["utterances"] as? [[String: Any]]
    else { throw BenchError("missing \(url.path); run ./make_audio.sh first") }
    return items.map {
        Utterance(
            id: $0["id"] as! String, ref: $0["ref"] as! String, orion: $0["orion"] as? Bool ?? false,
            sayVoice: $0["say_voice"] as! String,
            file: audioDir.appendingPathComponent($0["file"] as! String),
            durationS: $0["duration_s"] as! Double)
    }
}

/// The five assistant replies both TTS stages speak.
let ttsReplies: [String] = [
    "Done, music's paused.",
    "You've got two meetings tomorrow, the first one's at nine.",
    "Timer's set for twenty-five minutes, go get it.",
    "Honestly, I'd skip the takeout and make pasta, it's faster than delivery anyway.",
    "Heads up, your professor emailed about Friday's deadline; want me to read it?",
]

// MARK: - Misc

struct BenchError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

func log(_ s: String) {
    FileHandle.standardError.write(Data(("[voicebench] " + s + "\n").utf8))
}
