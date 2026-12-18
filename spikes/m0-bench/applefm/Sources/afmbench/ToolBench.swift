import Foundation
import FoundationModels

/// Result of one respond() call with the 14 stub tools.
struct ToolOutcome {
    var calls: [CallRecorder.Call] = []
    var content: String?
    var tToolMs: Double?
    var totalMs: Double = 0
    var promptTokens: Int?
    var cachedPromptTokens: Int?
    var outputTokens: Int?
    var thinkingChars: Int?
    var error: String?

    var callsJSON: JSON {
        .array(calls.map { .object([("name", .string($0.name)), ("arguments", $0.arguments)]) })
    }
}

struct ToolBench {
    let specs: [ToolSpec]
    let instructions: String
    let model: SystemLanguageModel
    let options: GenerationOptions
    let maxCalls: Int

    /// Fresh session per call. `prewarm` calls session.prewarm() first; `settle` waits before the
    /// request so both arms of the prewarm check idle for the same time. Timing starts right
    /// before respond().
    func run(_ prompt: String, prewarm: Bool = false, settle: Duration = .zero) async -> ToolOutcome {
        let recorder = CallRecorder()
        let tools: [any Tool] = specs.map { StubTool(spec: $0, recorder: recorder, maxCalls: maxCalls) }
        let session = LanguageModelSession(model: model, tools: tools, instructions: instructions)
        if prewarm { session.prewarm() }
        if settle > .zero { try? await Task.sleep(for: settle) }

        var out = ToolOutcome()
        recorder.markStart()
        let start = ContinuousClock.now
        do {
            let response = try await session.respond(to: prompt, options: options)
            out.totalMs = ms(since: start)
            out.content = response.content
            out.promptTokens = tokenCount(response.usage.input.totalTokenCount)
            out.cachedPromptTokens = out.promptTokens == nil ? nil : response.usage.input.cachedTokenCount
            out.outputTokens = tokenCount(response.usage.output.totalTokenCount)
            out.thinkingChars = thinkingChars(response.transcriptEntries,
                                              reasoningTokens: response.usage.output.reasoningTokenCount)
        } catch {
            out.totalMs = ms(since: start)
            out.error = describe(error)
        }
        out.calls = recorder.calls
        out.tToolMs = out.calls.first?.atMs
        return out
    }
}

func runToolsCommand(_ opts: Options, model: SystemLanguageModel) async throws {
    let runs = opts.int("--runs", default: 2)!
    let limit = opts.int("--limit", default: nil)
    let prewarmPairs = opts.int("--prewarm-pairs", default: 3)!
    let maxCalls = opts.int("--max-tool-calls", default: 8)!
    let evalDir = opts.url("--eval", default: Paths.evalDir)
    let outURL = opts.url("--out", default: Paths.toolsOut)
    let warmupPrompt = opts.value("--warmup-prompt") ?? "set the volume to 50"
    let settle = Duration.seconds(1)
    guard runs >= 1 else { throw JSONParseError(description: "--runs must be >= 1") }

    let toolsJSON = try JSON.load(evalDir.appending(path: "tools.json"))
    let commandsJSON = try JSON.load(evalDir.appending(path: "commands.json"))
    let promptsJSON = try JSON.load(evalDir.appending(path: "prompts.json"))
    guard let instructions = promptsJSON["tool_system"]?.stringValue,
          var commands = commandsJSON["commands"]?.arrayValue else {
        throw JSONParseError(description: "missing prompts.tool_system or commands.commands")
    }
    if let ids = opts.value("--ids") {
        let wanted = Set(ids.split(separator: ",").compactMap { Int($0) })
        commands = commands.filter { wanted.contains($0["id"]?.intValue ?? -1) }
    }
    if let limit { commands = Array(commands.prefix(limit)) }

    let specs = try ToolSchemas.load(from: toolsJSON)
    let bench = ToolBench(specs: specs, instructions: instructions, model: model,
                          options: GenerationOptions(samplingMode: .greedy), maxCalls: maxCalls)
    print("tools: \(specs.count) dynamic tools built; \(commands.count) commands x \(runs) runs")

    // 1. Untimed warm-up: the first request this process makes. Its time is reported as cold time.
    let warm = await bench.run(warmupPrompt)
    print(String(format: "warm-up (cold) request: %.0f ms, calls: %@, error: %@",
                 warm.totalMs, warm.calls.map(\.name).description, warm.error ?? "none"))

    // 2. Does session.prewarm() change first-request time on a fresh session? Interleaved pairs.
    var trials: [JSON] = []
    var withPrewarm: [Double] = []
    var without: [Double] = []
    for pair in 0..<prewarmPairs {
        for usePrewarm in (pair % 2 == 0 ? [false, true] : [true, false]) {
            let o = await bench.run(warmupPrompt, prewarm: usePrewarm, settle: settle)
            if o.error == nil { usePrewarm ? withPrewarm.append(o.totalMs) : without.append(o.totalMs) }
            trials.append(.object([
                ("pair", .int(pair)), ("prewarm", .bool(usePrewarm)),
                ("total_ms", .num(o.totalMs)), ("t_tool_ms", .num(o.tToolMs)),
                ("prompt_tokens", .int(o.promptTokens)), ("cached_prompt_tokens", .int(o.cachedPromptTokens)),
                ("error", .str(o.error)),
            ]))
        }
    }
    if prewarmPairs > 0 {
        print(String(format: "prewarm check: median without %.0f ms, with %.0f ms",
                     median(without) ?? .nan, median(withPrewarm) ?? .nan))
    }

    // 3. Timed runs.
    var records: [JSON] = []
    for runIndex in 1...runs {
        for cmd in commands {
            let id = cmd["id"]?.intValue ?? -1
            let text = cmd["text"]?.stringValue ?? ""
            let o = await bench.run(text)
            records.append(.object([
                ("model", .string(modelID)),
                ("run", .int(runIndex)),
                ("id", .int(id)),
                ("text", .string(text)),
                ("tool_calls", o.callsJSON),
                ("content", .str(o.content)),
                ("ttft_ms", .num(o.tToolMs)),
                ("t_tool_ms", .num(o.tToolMs)),
                ("total_ms", .num(o.totalMs)),
                ("prompt_tokens", .int(o.promptTokens)),
                ("output_tokens", .int(o.outputTokens)),
                ("decode_tps", .null),
                ("thinking_chars", .int(o.thinkingChars)),
                ("error", .str(o.error)),
            ]))
            let calls = o.calls.map { "\($0.name)(\($0.arguments.serialized().replacingOccurrences(of: "\n", with: "")))" }
            print(String(format: "run %d #%02d %6.0f ms  %@  %@", runIndex, id, o.totalMs,
                         calls.isEmpty ? "[no tool]" : calls.joined(separator: " "), o.error ?? ""))
        }
    }

    let meta: [(String, JSON)] = baseMeta(harness: "applefm/afmbench tools", model: model) + [
        ("settings", .object([
            ("runs", .int(runs)),
            ("limit", .int(limit)),
            ("ids", .str(opts.value("--ids"))),
            ("commands_run", .int(commands.count)),
            ("eval_dir", .string(evalDir.path)),
            ("instructions", .string("prompts.json tool_system")),
            ("tools", .int(specs.count)),
            ("tool_schema_source", .string("DynamicGenerationSchema generated at runtime from tools.json (names, descriptions, property order, required, enums, integer min/max)")),
            ("tool_stub_output", .string(StubTool.stubOutput)),
            ("max_tool_calls_per_command", .int(maxCalls)),
            ("sampling", .string("greedy")),
            ("temperature", .null),
            ("maximum_response_tokens", .null),
            ("tool_calling_mode", .string("framework default (allowed)")),
            ("guardrails", .string("default")),
            ("session", .string("fresh LanguageModelSession(model:tools:instructions:) per command, no prewarm, respond(to:options:)")),
        ])),
        ("cold_first_request_ms", .num(warm.totalMs)),
        ("warmup", .object([
            ("prompt", .string(warmupPrompt)),
            ("tool_calls", warm.callsJSON),
            ("content", .str(warm.content)),
            ("t_tool_ms", .num(warm.tToolMs)),
            ("total_ms", .num(warm.totalMs)),
            ("error", .str(warm.error)),
            ("note", .string("First request made by this process, untimed for results. The OS manages model residency, so whether the model was already loaded by another process is not observable here.")),
        ])),
        ("prewarm_check", .object([
            ("prompt", .string(warmupPrompt)),
            ("method", .string("After the warm-up, interleaved pairs of fresh sessions. Both arms idle \(settle) before respond(); the prewarm arm calls session.prewarm() before idling. Timing starts at respond().")),
            ("median_total_ms_without_prewarm", .num(median(without))),
            ("median_total_ms_with_prewarm", .num(median(withPrewarm))),
            ("trials", .array(trials)),
        ])),
        ("field_notes", .object([
            ("ttft_ms", .string("respond() is not streamed: equals t_tool_ms when a tool was called, else null")),
            ("t_tool_ms", .string("ms from just before respond() to the first stub tool call() invocation")),
            ("total_ms", .string("ms from just before respond() until it returned or threw")),
            ("tokens", .string("Response.usage input/output totalTokenCount for the whole respond() call (can span the tool-call step and the final answer); null when 0/unavailable or on error")),
            ("decode_tps", .string("null: respond() is not streamed, so decode time cannot be separated from prefill and tool round trips")),
            ("thinking_chars", .string("characters of visible reasoning entries in the response transcript (0 = none)")),
        ])),
    ]
    let doc = JSON.object([("meta", .object(meta)), ("records", .array(records))])
    try doc.write(to: outURL)
    print("wrote \(outURL.path)")
}
