import Foundation
import FoundationModels

/// Shared first-sentence rule: the text contains '.', '!' or '?' followed by whitespace or the
/// end of the text so far, or it has reached 12 words.
func reachedFirstSentence(_ text: String) -> Bool {
    if text.range(of: #"[.!?](\s|$)"#, options: .regularExpression) != nil { return true }
    return text.split(whereSeparator: \.isWhitespace).count >= 12
}

struct ChatOutcome {
    var ttftMs: Double?
    var firstSentenceMs: Double?
    var totalMs: Double = 0
    var outputTokens: Int?
    var reply = ""
    var error: String?
    /// Stream shape, for interpreting ttft: how many snapshots arrived and how much text the
    /// first visible one already held.
    var snapshots = 0
    var firstTextChars: Int?
    var firstTextAtMs: Double?
    var lastSnapshotAtMs: Double?
}

func runChatPrompt(_ prompt: String, instructions: String, model: SystemLanguageModel,
                   options: GenerationOptions) async -> ChatOutcome {
    let session = LanguageModelSession(model: model, instructions: instructions)
    var out = ChatOutcome()
    let start = ContinuousClock.now
    do {
        for try await snapshot in session.streamResponse(to: prompt, options: options) {
            let text: String = snapshot.content
            let now = ms(since: start)
            out.snapshots += 1
            out.lastSnapshotAtMs = now
            if out.ttftMs == nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.ttftMs = now
                out.firstTextChars = text.count
            }
            if out.firstSentenceMs == nil, reachedFirstSentence(text) { out.firstSentenceMs = now }
            out.reply = text
        }
        out.totalMs = ms(since: start)
        out.outputTokens = tokenCount(session.usage.output.totalTokenCount)
        // A reply that ends with neither terminal punctuation nor 12 words is one sentence.
        if out.firstSentenceMs == nil, out.ttftMs != nil { out.firstSentenceMs = out.totalMs }
    } catch {
        out.totalMs = ms(since: start)
        out.error = describe(error)
    }
    return out
}

func runChatCommand(_ opts: Options, model: SystemLanguageModel) async throws {
    let runs = opts.int("--runs", default: 2)!
    let limit = opts.int("--limit", default: nil)
    let evalDir = opts.url("--eval", default: Paths.evalDir)
    let outURL = opts.url("--out", default: Paths.chatOut)
    guard runs >= 1 else { throw JSONParseError(description: "--runs must be >= 1") }

    let promptsJSON = try JSON.load(evalDir.appending(path: "prompts.json"))
    guard let instructions = promptsJSON["chat_system"]?.stringValue,
          var prompts = promptsJSON["chat_prompts"]?.arrayValue?.compactMap(\.stringValue) else {
        throw JSONParseError(description: "missing prompts.chat_system or prompts.chat_prompts")
    }
    if let limit { prompts = Array(prompts.prefix(limit)) }
    let options = GenerationOptions(samplingMode: .greedy)
    print("chat: \(prompts.count) prompts x \(runs) runs")

    // Untimed warm-up so the first timed prompt doesn't carry model load time.
    let warmPrompt = "hey"
    let warm = await runChatPrompt(warmPrompt, instructions: instructions, model: model, options: options)
    print(String(format: "warm-up (cold) request: %.0f ms, error: %@", warm.totalMs, warm.error ?? "none"))

    var records: [JSON] = []
    var streamShape: [JSON] = []
    for runIndex in 1...runs {
        for (idx, prompt) in prompts.enumerated() {
            let o = await runChatPrompt(prompt, instructions: instructions, model: model, options: options)
            records.append(.object([
                ("model", .string(modelID)),
                ("run", .int(runIndex)),
                ("prompt_idx", .int(idx)),
                ("prompt", .string(prompt)),
                ("ttft_ms", .num(o.ttftMs)),
                ("first_sentence_ms", .num(o.firstSentenceMs)),
                ("total_ms", .num(o.totalMs)),
                ("output_tokens", .int(o.outputTokens)),
                ("decode_tps", .null),
                ("reply", .string(o.reply)),
                ("error", .str(o.error)),
            ]))
            streamShape.append(.object([
                ("run", .int(runIndex)), ("prompt_idx", .int(idx)), ("snapshots", .int(o.snapshots)),
                ("first_text_chars", .int(o.firstTextChars)), ("reply_chars", .int(o.reply.count)),
                ("last_snapshot_ms", .num(o.lastSnapshotAtMs)),
            ]))
            print(String(format: "run %d p%d ttft %6.0f  sentence %6.0f  total %6.0f ms  %@", runIndex, idx,
                         o.ttftMs ?? .nan, o.firstSentenceMs ?? .nan, o.totalMs, o.error ?? o.reply))
        }
    }

    let meta: [(String, JSON)] = baseMeta(harness: "applefm/afmbench chat", model: model) + [
        ("settings", .object([
            ("runs", .int(runs)),
            ("limit", .int(limit)),
            ("prompts_run", .int(prompts.count)),
            ("eval_dir", .string(evalDir.path)),
            ("instructions", .string("prompts.json chat_system")),
            ("sampling", .string("greedy")),
            ("temperature", .null),
            ("maximum_response_tokens", .null),
            ("guardrails", .string("default")),
            ("session", .string("fresh LanguageModelSession(model:instructions:) per prompt, no tools, no prewarm, streamResponse(to:options:)")),
        ])),
        ("cold_first_request_ms", .num(warm.totalMs)),
        ("warmup", .object([
            ("prompt", .string(warmPrompt)),
            ("ttft_ms", .num(warm.ttftMs)),
            ("total_ms", .num(warm.totalMs)),
            ("error", .str(warm.error)),
        ])),
        ("stream_shape", .array(streamShape)),
        ("field_notes", .object([
            ("ttft_ms", .string("ms from just before streamResponse() to the first snapshot with non-whitespace text")),
            ("first_sentence_ms", .string("first snapshot whose text has [.!?] followed by whitespace or end of text so far, or >= 12 words; if the stream ends with neither, total_ms")),
            ("total_ms", .string("ms until the stream finished or threw")),
            ("output_tokens", .string("session.usage.output.totalTokenCount after the stream; null when 0/unavailable or on error")),
            ("decode_tps", .string("null: snapshots arrive in bursts (in the smoke test the first visible snapshot already held most of the reply), so decode time can't be separated from time to first text. output_tokens / total_ms is an end-to-end rate, not decode speed.")),
            ("thinking", .string("no reasoning level is requested; snapshots are the reply text (ResponseStream<String>), so nothing to exclude")),
        ])),
    ]
    let doc = JSON.object([("meta", .object(meta)), ("records", .array(records))])
    try doc.write(to: outURL)
    print("wrote \(outURL.path)")
}
