import Foundation
import FoundationModels

// afmbench: M0 spike harness for Apple's on-device Foundation Model.
//   afmbench tools [--runs N] [--limit K] [--ids 1,9,24] [--out PATH] [--eval DIR] [--prewarm-pairs N]
//   afmbench chat  [--runs N] [--limit K] [--out PATH] [--eval DIR]
//   afmbench schemas [--eval DIR]   (prints the generated tool schemas; no model call)

let opts = Options(args: Array(CommandLine.arguments.dropFirst()))
let model = SystemLanguageModel.default
print("SystemLanguageModel.default.availability: \(model.availability)")
print("variant: \(model.variant.displayName), contextSize: \(model.contextSize)")

let usage = "usage: afmbench tools|chat|schemas [--runs N] [--limit K] [--out PATH] [--eval DIR]"

do {
    switch opts.args.first {
    case "schemas":
        let tools = try JSON.load(opts.url("--eval", default: Paths.evalDir).appending(path: "tools.json"))
        for spec in try ToolSchemas.load(from: tools) {
            print("== \(spec.name): \(spec.description)\n\(spec.parameters.debugDescription)")
        }
    case "tools", "chat":
        guard model.isAvailable else {
            print("model unavailable; nothing measured")
            exit(2)
        }
        if opts.args.first == "tools" {
            try await runToolsCommand(opts, model: model)
        } else {
            try await runChatCommand(opts, model: model)
        }
    default:
        print(usage)
        exit(64)
    }
} catch {
    print("error: \(describe(error))")
    exit(1)
}
