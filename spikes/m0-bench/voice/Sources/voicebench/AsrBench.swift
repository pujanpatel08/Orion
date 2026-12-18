import AVFoundation
import FluidAudio
import Foundation

func selectUtterances(_ o: Options) throws -> [(Utterance, [Float])] {
    var utts = try loadManifest(audioDir: o.audioDir)
    if let ids = o.ids { utts = utts.filter { ids.contains($0.id) } }
    if let n = o.limit { utts = Array(utts.prefix(n)) }
    guard !utts.isEmpty else { throw BenchError("no utterances selected") }
    let pad = [Float](repeating: 0, count: o.leadSilenceMs * 16)
    return try utts.map { ($0, pad + (try loadWav16kMono($0.file))) }
}

func werSummary(_ recs: [[String: Any]], subsetIds: Set<String>? = nil) -> Any {
    let r = recs.filter { subsetIds == nil || subsetIds!.contains($0["id"] as! String) }
    return corpusWER(r.compactMap { $0["wer"] as? [String: Any] }) as Any? ?? NSNull()
}

// MARK: - a) asr-stream: Parakeet EOU 120M, 320 ms chunks

/// Feeds 320 ms buffers (5120 samples) back to back, as fast as the model takes them.
/// final_latency_ms = from handing over the last buffer to finish() returning the final transcript.
func runEouOnce(_ m: StreamingEouAsrManager, _ samples: [Float]) async throws -> [String: Any] {
    await m.reset()
    let feed = 5120
    var chunks: [ArraySlice<Float>] = []
    var i = 0
    while i < samples.count { chunks.append(samples[i..<min(i + feed, samples.count)]); i += feed }
    let bufs = chunks.map(pcmBuffer)  // built before timing
    let tStart = nowNs()
    for b in bufs.dropLast() { _ = try await m.process(audioBuffer: b) }
    let tLast = nowNs()
    _ = try await m.process(audioBuffer: bufs.last!)
    let rawEou = await m.getEouTimestampsMs().count
    let eou = await m.eouDetected
    let text = try await m.finish()
    let tEnd = nowNs()
    let audioS = Double(samples.count) / 16000
    let totalMs = msSince(tStart, tEnd)
    return [
        "final_latency_ms": r3(msSince(tLast, tEnd)), "total_ms": r3(totalMs),
        "rtfx": r3(audioS / (totalMs / 1000)), "audio_s": r3(audioS), "feeds": bufs.count,
        "raw_eou_tokens_before_finish": rawEou, "eou_confirmed": eou, "text": text,
    ]
}

func benchAsrStream(_ o: Options) async throws -> [String: Any] {
    let items = try selectUtterances(o)
    var mem = [memorySnapshot("start")]
    var mgr: StreamingEouAsrManager? = StreamingEouAsrManager(chunkSize: .ms320)
    let firstLoad = try await timedLoad("asr-stream first_load") { try await mgr!.loadModels() }
    mem.append(memorySnapshot("after_first_load"))

    // First inference (discarded from warm stats)
    let first = try await runEouOnce(mgr!, items[0].1)
    var recs: [[String: Any]] = []
    for rep in 0..<o.reps {
        for (u, s) in items {
            var r = try await runEouOnce(mgr!, s)
            r["id"] = u.id; r["rep"] = rep; r["voice"] = u.sayVoice; r["orion"] = u.orion
            r["wer"] = werRecord(ref: u.ref, hyp: r["text"] as! String)
            recs.append(r)
        }
        log("asr-stream rep \(rep + 1)/\(o.reps) done")
    }
    mem.append(memorySnapshot("after_warm_runs"))
    var loads = [firstLoad]
    if o.reload {
        mgr = nil
        let m2 = StreamingEouAsrManager(chunkSize: .ms320)
        loads.append(try await timedLoad("asr-stream second_load") { try await m2.loadModels() })
        mem.append(memorySnapshot("after_second_load"))
        await m2.cleanup()
    }
    let rep0 = recs.filter { ($0["rep"] as! Int) == 0 }
    let orionIds = Set(items.filter { $0.0.orion }.map { $0.0.id })
    let cmdIds = Set(items.filter { !$0.0.orion }.map { $0.0.id })
    return [
        "model": ["name": "Parakeet EOU 120M (streaming, 320 ms)", "fluidaudio_variant": "StreamingChunkSize.ms320",
                  "hf_repo": "FluidInference/parakeet-realtime-eou-120m-coreml/320ms",
                  "compute_units": "MLModelConfiguration default (.all)", "eou_debounce_ms": 1280],
        "settings": ["feed_samples": 5120, "feed_ms": 320, "model_chunk_samples": StreamingChunkSize.ms320.chunkSamples,
                     "model_shift_samples": StreamingChunkSize.ms320.shiftSamples,
                     "feeding": "back to back, no real-time pacing; no trailing silence beyond what `say` renders",
                     "rearm_on_eou": false, "warm_reps": o.reps, "utterances": items.count],
        "loads": loads, "first_inference": first, "memory": mem, "records": recs,
        "summary": [
            "final_latency_ms": stats(recs.map { $0["final_latency_ms"] as! Double }),
            "total_ms": stats(recs.map { $0["total_ms"] as! Double }),
            "rtfx": stats(recs.map { $0["rtfx"] as! Double }),
            "wer_all_rep0": werSummary(rep0), "wer_commands_rep0": werSummary(rep0, subsetIds: cmdIds),
            "wer_orion_rep0": werSummary(rep0, subsetIds: orionIds),
            "transcripts_identical_across_reps": Set(recs.map { "\($0["id"]!)|\($0["text"]!)" }).count == items.count,
        ],
    ]
}

// MARK: - b) asr-final: Parakeet Ultra batch (+ custom vocabulary on the "Orion" utterances)

func transcribeOnce(_ asr: AsrManager, _ samples: [Float]) async throws -> (ASRResult, Double) {
    var st = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
    let t0 = nowNs()
    let r = try await asr.transcribe(samples, decoderState: &st)
    return (r, msSince(t0))
}

func benchAsrFinal(_ o: Options) async throws -> [String: Any] {
    let items = try selectUtterances(o)
    var mem = [memorySnapshot("start")]
    var asr: AsrManager? = AsrManager(config: .default)
    let firstLoad = try await timedLoad("asr-final first_load (ultra)") {
        let models = try await AsrModels.downloadAndLoad(version: .ultra)
        try await asr!.loadModels(models)
    }
    mem.append(memorySnapshot("after_first_load"))
    let (fr, fms) = try await transcribeOnce(asr!, items[0].1)
    let first: [String: Any] = ["ms": r3(fms), "text": fr.text]

    func runSet(_ label: String, _ subset: [(Utterance, [Float])],
                rescore: ((ASRResult, [Float]) async -> (String, Double, [String]))? = nil) async throws -> [[String: Any]] {
        var recs: [[String: Any]] = []
        for rep in 0..<o.reps {
            for (u, s) in subset {
                let (r, ms) = try await transcribeOnce(asr!, s)
                var text = r.text
                var rec: [String: Any] = ["id": u.id, "rep": rep, "voice": u.sayVoice, "orion": u.orion,
                                          "decode_ms": r3(ms), "audio_s": r3(Double(s.count) / 16000)]
                var total = ms
                if let rescore {
                    let (t2, rms, detected) = await rescore(r, s)
                    text = t2; total += rms
                    rec["rescore_ms"] = r3(rms); rec["ctc_detected_terms"] = detected; rec["text_before_rescore"] = r.text
                }
                rec["latency_ms"] = r3(total)
                rec["rtfx"] = r3((Double(s.count) / 16000) / (total / 1000))
                rec["text"] = text
                rec["wer"] = werRecord(ref: u.ref, hyp: text)
                rec["has_orion"] = text.lowercased().contains("orion")
                recs.append(rec)
            }
        }
        log("asr-final \(label): \(recs.count) runs")
        return recs
    }
    func summarize(_ recs: [[String: Any]], _ subset: [(Utterance, [Float])]) -> [String: Any] {
        let rep0 = recs.filter { ($0["rep"] as! Int) == 0 }
        return [
            "latency_ms": stats(recs.map { $0["latency_ms"] as! Double }),
            "rtfx": stats(recs.map { $0["rtfx"] as! Double }),
            "wer_rep0": werSummary(rep0),
            "orion_recognized_rep0": "\(rep0.filter { ($0["has_orion"] as! Bool) }.count)/\(rep0.count)",
        ]
    }

    let base = try await runSet("baseline", items)
    let orionItems = items.filter { $0.0.orion }
    let cmdIds = Set(items.filter { !$0.0.orion }.map { $0.0.id })
    var baseSummary = summarize(base, items)
    baseSummary["wer_commands_rep0"] = werSummary(base.filter { ($0["rep"] as! Int) == 0 }, subsetIds: cmdIds)
    var result: [String: Any] = [
        "model": ["name": "Parakeet Ultra (moondream post-training of TDT 0.6B v3)", "fluidaudio_variant": "AsrModelVersion.ultra",
                  "hf_repo": "FluidInference/parakeet-ultra-coreml", "encoder": "int8 (default), ANE (default units)",
                  "why": "design doc calls it 'Parakeet Ultra'; FluidAudio ships it directly"],
        "settings": ["api": "AsrManager.transcribe([Float]) with a fresh TdtDecoderState per utterance, ASRConfig.default",
                     "warm_reps": o.reps, "utterances": items.count],
        "loads": [firstLoad], "first_inference": first, "records_baseline": base, "summary_baseline": baseSummary,
    ]

    if o.vocab && !orionItems.isEmpty {
        let terms = [CustomVocabularyTerm(text: "Orion")]
        // (1) Decode-time biasing on the TDT joint (v3 family, no extra model)
        await asr!.setCustomVocabulary(terms)
        let biased = try await runSet("decode-time vocab", orionItems)
        await asr!.setCustomVocabulary([])
        // (2) CTC keyword spotting + rescoring with Parakeet CTC 110M (the design's plan)
        var ctcLoad: [String: Any] = [:]
        var ctcSession: VocabularyBoostingSession?
        ctcLoad = try await timedLoad("ctc110m first_load") {
            let ctc = try await CtcModels.downloadAndLoad(variant: .ctc110m)
            ctcSession = try await VocabularyBoostingSession(
                vocabulary: CustomVocabularyContext(terms: terms), ctcModels: ctc)
        }
        mem.append(memorySnapshot("after_ctc_load"))
        let session = ctcSession!
        let ctcRecs = try await runSet("ctc rescoring", orionItems) { r, s in
            let t0 = nowNs()
            let out = await session.rescore(text: r.text, tokenTimings: r.tokenTimings ?? [], audioSamples: s)
            return (out?.text ?? r.text, msSince(t0), out?.detectedTerms ?? [])
        }
        let baseOrion = base.filter { ($0["orion"] as! Bool) }
        result["vocabulary"] = [
            "terms": ["Orion"],
            "baseline_on_orion_utts": summarize(baseOrion, orionItems),
            "decode_time_bias": ["api": "AsrManager.setCustomVocabulary (NemotronVocabularyBias on TDT joint top-K)",
                                 "summary": summarize(biased, orionItems), "records": biased],
            "ctc_rescoring": ["api": "VocabularyBoostingSession.rescore after transcribe",
                              "hf_repo": "FluidInference/parakeet-ctc-110m-coreml", "load": ctcLoad,
                              "summary": summarize(ctcRecs, orionItems), "records": ctcRecs],
        ]
    } else {
        result["vocabulary"] = ["skipped": o.vocab ? "no Orion utterances selected" : "--no-vocab"]
    }
    mem.append(memorySnapshot("after_warm_runs"))
    if o.reload {
        asr = nil
        let a2 = AsrManager(config: .default)
        let l2 = try await timedLoad("asr-final second_load (ultra)") {
            let models = try await AsrModels.downloadAndLoad(version: .ultra)
            try await a2.loadModels(models)
        }
        result["loads"] = [firstLoad, l2]
        mem.append(memorySnapshot("after_second_load"))
    }
    result["memory"] = mem
    return result
}
