import Foundation

// voicebench: throwaway M0 benchmark for FluidAudio on this Mac.
// Usage: voicebench <stage|all|machine-state> [options]   (see README.md)

let fluidAudioTag = "v0.18.7"

struct Options {
    var stage = ""
    var out: URL
    var audioDir: URL
    var ttsDir: URL
    var limit: Int? = nil
    var ids: [String]? = nil
    var reps = 5
    var voices: [String]? = nil
    var vocab = true
    var reload = true
    var label = "state"
    var leadSilenceMs = 0
    let packageDir: URL
}

func packageDirectory() -> URL {
    var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
    for _ in 0..<6 {
        if FileManager.default.fileExists(atPath: dir.appendingPathComponent("Package.swift").path) { return dir }
        dir.deleteLastPathComponent()
    }
    return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
}

func parseOptions() throws -> Options {
    let pkg = packageDirectory()
    var o = Options(
        out: pkg.appendingPathComponent("../results/voice.json").standardizedFileURL,
        audioDir: pkg.appendingPathComponent("audio"),
        ttsDir: pkg.appendingPathComponent("audio/tts"), packageDir: pkg)
    var args = Array(CommandLine.arguments.dropFirst())
    guard !args.isEmpty else { throw BenchError(usage) }
    o.stage = args.removeFirst()
    func val(_ flag: String) throws -> String {
        guard !args.isEmpty else { throw BenchError("\(flag) needs a value") }
        return args.removeFirst()
    }
    func path(_ s: String) -> URL {
        s.hasPrefix("/") ? URL(fileURLWithPath: s)
            : URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(s).standardizedFileURL
    }
    while !args.isEmpty {
        let a = args.removeFirst()
        switch a {
        case "--out": o.out = path(try val(a))
        case "--audio-dir": o.audioDir = path(try val(a))
        case "--tts-dir": o.ttsDir = path(try val(a))
        case "--limit": o.limit = Int(try val(a))
        case "--ids": o.ids = try val(a).split(separator: ",").map(String.init)
        case "--reps": o.reps = max(1, Int(try val(a)) ?? 5)
        case "--voices": o.voices = try val(a).split(separator: ",").map(String.init)
        case "--no-vocab": o.vocab = false
        case "--no-reload": o.reload = false
        case "--label": o.label = try val(a)
        case "--lead-silence-ms": o.leadSilenceMs = max(0, Int(try val(a)) ?? 0)
        default: throw BenchError("unknown option \(a)\n\(usage)")
        }
    }
    return o
}

let usage = """
    usage: voicebench <stage> [--out FILE] [--reps N] [--limit N] [--ids a,b] [--voices a,b] [--audio-dir DIR]
                              [--tts-dir DIR] [--no-vocab] [--no-reload]
      stages: asr-stream | asr-final | vad | tts-phonon | tts-kokoro | all
              machine-state --label NAME   (adds machine state to the output file's meta)
              selftest                     (checks the WER normalizer; no models)
      --reps N     warm repetitions per item (default 5)
      --limit N    only the first N utterances / sentences (smoke tests)
      --ids a,b    only these utterance ids (see utterances.json)
      --lead-silence-ms N   prepend N ms of digital silence to each test file (ASR stages; default 0)
    """

/// Path relative to the package dir, so no user paths land in results.
func rel(_ url: URL, _ o: Options) -> String {
    let base = o.packageDir.standardizedFileURL.path + "/"
    let p = url.standardizedFileURL.path
    return p.hasPrefix(base) ? String(p.dropFirst(base.count)) : url.lastPathComponent
}

/// Read-modify-write the shared results file: replace one stage (or one machine-state label).
func writeResult(_ o: Options, stage: String?, payload: [String: Any], machineStateLabel: String? = nil) throws {
    var root: [String: Any] = [:]
    if let d = FileManager.default.contents(atPath: o.out.path),
        let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
    { root = j }
    var meta = root["meta"] as? [String: Any] ?? [:]
    meta["harness"] = "voicebench (spikes/m0-bench/voice)"
    meta["fluidaudio"] = ["tag": fluidAudioTag, "commit": "a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb", "source": "vendor/FluidAudio checkout of the tag; manifest patched by fetch_fluidaudio.sh to drop the optional NeMo binary target",
                          "traits": ["TTS"]]
    meta["machine"] = machineInfo()
    meta["updated"] = isoNow()
    meta["test_audio"] = "macOS `say` voices (Daniel en_GB, Samantha en_US, Reed en_US), 16 kHz mono PCM16. "
        + "Synthetic speech is only a stand-in for the owner's voice; WER on it says little about real use."
    meta["timing_notes"] = "All times are wall clock on a monotonic clock (CLOCK_UPTIME_RAW) inside one process per stage. "
        + "'first_load' is the first model load in the process (includes a CoreML/ANE compile unless the OS compile "
        + "cache for this executable already has it; 'included_download' flags loads that also downloaded). "
        + "'second_load' reloads in the same process after the warm runs. Warm stats exclude the first inference."
    if let label = machineStateLabel {
        var ms = meta["machine_state"] as? [String: Any] ?? [:]
        ms[label] = payload
        meta["machine_state"] = ms
    }
    root["meta"] = meta
    if let stage {
        var stages = root["stages"] as? [String: Any] ?? [:]
        stages[stage] = payload
        root["stages"] = stages
    }
    try FileManager.default.createDirectory(at: o.out.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: o.out)
    log("wrote \(o.out.lastPathComponent) [\(stage ?? "meta")]")
}

func runStage(_ name: String, _ o: Options) async throws {
    let t0 = nowNs()
    let started = isoNow()
    var payload: [String: Any]
    do {
        switch name {
        case "asr-stream": payload = try await benchAsrStream(o)
        case "asr-final": payload = try await benchAsrFinal(o)
        case "vad": payload = try await benchVad(o)
        case "tts-phonon": payload = try await benchPhonon(o)
        case "tts-kokoro": payload = try await benchKokoro(o)
        default: throw BenchError("unknown stage \(name)\n\(usage)")
        }
    } catch let e as BenchError where e.description.hasPrefix("unknown stage") {
        throw e
    } catch {
        log("\(name) FAILED: \(error)")
        payload = ["error": String(describing: error)]
    }
    payload["stage_started"] = started
    payload["stage_wall_s"] = r3(msSince(t0) / 1000)
    payload["power"] = powerSource()
    payload["settings_cli"] = ["reps": o.reps, "lead_silence_ms": o.leadSilenceMs, "ids": o.ids.map { $0 as Any } ?? NSNull(), "limit": o.limit.map { $0 as Any } ?? NSNull(), "voices": o.voices.map { $0 as Any } ?? NSNull(),
                               "vocab": o.vocab, "reload": o.reload]
    try writeResult(o, stage: name, payload: payload)
}

do {
    let o = try parseOptions()
    switch o.stage {
    case "selftest":
        exit(selfTest() ? 0 : 1)
    case "machine-state":
        try writeResult(o, stage: nil, payload: machineState(), machineStateLabel: o.label)
    case "all":
        for s in ["vad", "asr-stream", "asr-final", "tts-phonon", "tts-kokoro"] { try await runStage(s, o) }
    default:
        try await runStage(o.stage, o)
    }
} catch {
    log("error: \(error)")
    exit(1)
}
