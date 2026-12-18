import FluidAudio
import Foundation

// MARK: - c) vad: Silero VAD via FluidAudio

/// FluidAudio v0.18.7 ships one Silero export: `silero-vad-unified-256ms-v6.2.1`, which takes 4096 new
/// samples (256 ms) per call. A 512-sample (32 ms) call is accepted but padded to 4096 inside
/// FluidAudio, so it costs a full 256 ms inference. Both granularities are measured.
func benchVad(_ o: Options) async throws -> [String: Any] {
    let items = try selectUtterances(o)
    var mem = [memorySnapshot("start")]
    var vad: VadManager?
    let firstLoad = try await timedLoad("vad first_load") { vad = try await VadManager(config: .default) }
    mem.append(memorySnapshot("after_first_load"))
    let v = vad!

    func pass(_ chunk: Int) async throws -> (times: [Double], speechChunks: Int, total: Int) {
        var times: [Double] = []
        var speech = 0
        for (_, s) in items {
            var state = await v.makeStreamState()
            var i = 0
            while i < s.count {
                let c = Array(s[i..<min(i + chunk, s.count)])
                let t0 = nowNs()
                let r = try await v.processStreamingChunk(c, state: state)
                times.append(msSince(t0))
                state = r.state
                if r.probability >= 0.5 { speech += 1 }
                i += chunk
            }
        }
        return (times, speech, times.count)
    }
    // First call (discarded)
    var st = await v.makeStreamState()
    let t0 = nowNs()
    st = try await v.processStreamingChunk(Array(items[0].1.prefix(4096)), state: st).state
    let first: [String: Any] = ["ms": r3(msSince(t0))]

    var native: [Double] = [], small: [Double] = []
    var speechNative = 0, totalNative = 0, speechSmall = 0, totalSmall = 0
    for rep in 0..<o.reps {
        let a = try await pass(4096); native += a.times; speechNative += a.speechChunks; totalNative += a.total
        let b = try await pass(512); small += b.times; speechSmall += b.speechChunks; totalSmall += b.total
        log("vad rep \(rep + 1)/\(o.reps) done")
    }
    mem.append(memorySnapshot("after_warm_runs"))
    var loads = [firstLoad]
    if o.reload {
        vad = nil
        var v2: VadManager?
        loads.append(try await timedLoad("vad second_load") { v2 = try await VadManager(config: .default) })
        _ = v2
        mem.append(memorySnapshot("after_second_load"))
    }
    return [
        "model": ["name": "Silero VAD", "fluidaudio_model": ModelNames.VAD.sileroVad,
                  "hf_repo": "FluidInference/silero-vad-coreml", "compute_units": "VadConfig.default"],
        "settings": ["api": "VadManager.processStreamingChunk (model call + Silero-style hysteresis), per-call timing",
                     "warm_reps": o.reps, "utterances": items.count],
        "note": "This FluidAudio release has no 512-sample Silero model: 512-sample calls are padded to 4096 "
            + "inside FluidAudio, so per_512_sample_call_ms is a full 256 ms inference. The design doc's 'v6.3' is "
            + "not what FluidAudio ships (v6.2.1).",
        "loads": loads, "first_inference": first, "memory": mem,
        "summary": [
            "per_4096_sample_call_ms (256 ms audio, native)": stats(native),
            "per_512_sample_call_ms (32 ms audio, padded to 4096)": stats(small),
            "speech_fraction_native": totalNative == 0 ? NSNull() as Any : r3(Double(speechNative) / Double(totalNative)),
            "speech_fraction_512": totalSmall == 0 ? NSNull() as Any : r3(Double(speechSmall) / Double(totalSmall)),
        ],
    ]
}

// MARK: - d) tts-phonon: Gradium Phonon 31m EN via PocketTtsSmallManager

let phononPreferredVoices = ["en_gb_Hugh", "en_gb_Edwin", "en_gb_Alfie", "en_gb_Spencer", "en_gb_Toby",
                             "en_gb_Teddy", "en_gb_Reuben"]

func selectReplies(_ o: Options) -> [String] { o.limit.map { Array(ttsReplies.prefix($0)) } ?? ttsReplies }

func benchPhonon(_ o: Options) async throws -> [String: Any] {
    let replies = selectReplies(o)
    var mem = [memorySnapshot("start")]
    var tts: PocketTtsSmallManager? = PocketTtsSmallManager(model: .phonon31m)
    let firstLoad = try await timedLoad("phonon first_load") { try await tts!.initialize() }
    mem.append(memorySnapshot("after_first_load"))
    let m = tts!
    let all = try await m.availableVoices().sorted()
    let lowerMap = Dictionary(all.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
    let wanted = o.voices ?? phononPreferredVoices
    let voices = Array(wanted.compactMap { lowerMap[$0.lowercased()] }.prefix(o.voices == nil ? 3 : wanted.count))
    guard !voices.isEmpty else { throw BenchError("none of \(wanted) in Phonon voices: \(all)") }
    let sr = Double(PocketTtsConstants.audioSampleRate)
    let seed: UInt64 = 42

    func synth(_ text: String, _ voice: String) async throws -> (ttfa: Double?, total: Double, samples: [Float], frames: Int) {
        let t0 = nowNs()
        var ttfa: Double?
        var samples: [Float] = []
        var frames = 0
        for try await f in try await m.synthesizeStreaming(text: text, voice: voice, seed: seed) {
            if ttfa == nil && !f.samples.isEmpty { ttfa = msSince(t0) }
            samples += f.samples
            frames += 1
        }
        return (ttfa, msSince(t0), samples, frames)
    }

    var firstUse: [[String: Any]] = []
    var recs: [[String: Any]] = []
    for voice in voices {
        // First use of a voice: prefill of its conditioning rows (cached afterwards); excluded from warm stats.
        let f = try await synth(replies[0], voice)
        firstUse.append(["voice": voice, "ttfa_ms": f.ttfa.map { r3($0) as Any } ?? NSNull(), "total_ms": r3(f.total)])
        for (si, text) in replies.enumerated() {
            for rep in 0..<o.reps {
                let r = try await synth(text, voice)
                let audioS = Double(r.samples.count) / sr
                recs.append([
                    "voice": voice, "sentence_idx": si, "rep": rep, "ttfa_ms": r.ttfa.map { r3($0) as Any } ?? NSNull(),
                    "total_ms": r3(r.total), "audio_s": r3(audioS), "rtfx": r3(audioS / (r.total / 1000)),
                    "frames": r.frames,
                ])
                if rep == 0 {
                    try writeWav(r.samples, sampleRate: Int(sr),
                                 to: o.ttsDir.appendingPathComponent("phonon/\(voice)_s\(si + 1).wav"))
                }
            }
        }
        log("phonon \(voice) done")
    }
    mem.append(memorySnapshot("after_warm_runs"))
    var loads = [firstLoad]
    if o.reload {
        tts = nil
        let t2 = PocketTtsSmallManager(model: .phonon31m)
        loads.append(try await timedLoad("phonon second_load") { try await t2.initialize() })
        mem.append(memorySnapshot("after_second_load"))
    }
    var perVoice: [String: Any] = [:]
    for v in voices {
        let rv = recs.filter { ($0["voice"] as! String) == v }
        perVoice[v] = ["ttfa_ms": stats(rv.compactMap { $0["ttfa_ms"] as? Double }),
                       "total_ms": stats(rv.map { $0["total_ms"] as! Double }),
                       "rtfx": stats(rv.map { $0["rtfx"] as! Double })]
    }
    return [
        "model": ["name": "Gradium Phonon 31m EN (Apache-2.0)", "fluidaudio_variant": "PocketTtsSmallModel.phonon31m",
                  "hf_repo": "FluidInference/pocket-tts-coreml/phonon/phonon-31m-en",
                  "compute_units": ".cpuAndNeuralEngine (default)", "mimi_precision": "fp32 (default)"],
        "settings": ["api": "synthesizeStreaming (80 ms frames); ttfa = first non-empty frame; seed 42, default temperature",
                     "replies": replies, "warm_reps": o.reps,
                     "wav_note": "saved WAVs are the raw streamed frames (no de-esser), 24 kHz, rep 0"],
        "voices_available": all, "voices_used": voices,
        "loads": loads, "first_use_per_voice": firstUse, "memory": mem, "records": recs,
        "summary": ["ttfa_ms": stats(recs.compactMap { $0["ttfa_ms"] as? Double }),
                    "total_ms": stats(recs.map { $0["total_ms"] as! Double }),
                    "rtfx": stats(recs.map { $0["rtfx"] as! Double }), "per_voice": perVoice],
        "wav_dir": rel(o.ttsDir.appendingPathComponent("phonon"), o),
    ]
}

// MARK: - e) tts-kokoro: Kokoro-82M via KokoroAneManager v3

func benchKokoro(_ o: Options) async throws -> [String: Any] {
    let replies = selectReplies(o)
    let voices = o.voices ?? ["bm_george", "bm_fable"]
    var mem = [memorySnapshot("start")]
    var tts: KokoroAneManager? = KokoroAneManager(version: .v3)
    let firstLoad = try await timedLoad("kokoro first_load") { try await tts!.initialize(preloadVoices: Set(voices)) }
    mem.append(memorySnapshot("after_first_load"))
    let m = tts!

    var firstUse: [[String: Any]] = []
    var recs: [[String: Any]] = []
    for voice in voices {
        let t0 = nowNs()
        let f = try await m.synthesizeDetailed(text: replies[0], voice: voice)
        firstUse.append(["voice": voice, "total_ms": r3(msSince(t0)), "used_fast_vocoder": f.usedFastVocoder])
        for (si, text) in replies.enumerated() {
            for rep in 0..<o.reps {
                let t1 = nowNs()
                let r = try await m.synthesizeDetailed(text: text, voice: voice)
                let ms = msSince(t1)
                let audioS = Double(r.samples.count) / Double(r.sampleRate)
                recs.append([
                    "voice": voice, "sentence_idx": si, "rep": rep, "latency_ms": r3(ms), "audio_s": r3(audioS),
                    "rtfx": r3(audioS / (ms / 1000)), "stage_total_ms": r3(r.timings.totalMs),
                    "used_fast_vocoder": r.usedFastVocoder,
                ])
                if rep == 0 {
                    try writeWav(r.samples, sampleRate: r.sampleRate,
                                 to: o.ttsDir.appendingPathComponent("kokoro/\(voice)_s\(si + 1).wav"))
                }
            }
        }
        log("kokoro \(voice) done")
    }
    mem.append(memorySnapshot("after_warm_runs"))
    var loads = [firstLoad]
    if o.reload {
        await m.cleanup()
        tts = nil
        let t2 = KokoroAneManager(version: .v3)
        loads.append(try await timedLoad("kokoro second_load") { try await t2.initialize(preloadVoices: Set(voices)) })
        mem.append(memorySnapshot("after_second_load"))
    }
    var perVoice: [String: Any] = [:]
    for v in voices {
        let rv = recs.filter { ($0["voice"] as! String) == v }
        perVoice[v] = ["latency_ms": stats(rv.map { $0["latency_ms"] as! Double }),
                       "rtfx": stats(rv.map { $0["rtfx"] as! Double })]
    }
    return [
        "model": ["name": "Kokoro-82M (Apache-2.0)", "fluidaudio_variant": "KokoroAneManager(version: .v3), defaults",
                  "hf_repo": "FluidInference/kokoro-82m-coreml (ANE-v3)",
                  "compute_units": "KokoroAneComputeUnits.default", "folded_generator": "default (true)"],
        "settings": ["api": "synthesizeDetailed (not streaming: latency = whole reply = time to first audio)",
                     "replies": replies, "warm_reps": o.reps, "wav_note": "24 kHz, rep 0"],
        "voices_used": voices, "loads": loads, "first_use_per_voice": firstUse, "memory": mem, "records": recs,
        "summary": ["latency_ms": stats(recs.map { $0["latency_ms"] as! Double }),
                    "rtfx": stats(recs.map { $0["rtfx"] as! Double }), "per_voice": perVoice],
        "wav_dir": rel(o.ttsDir.appendingPathComponent("kokoro"), o),
    ]
}
