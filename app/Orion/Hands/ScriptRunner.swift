import Foundation

/// Runs a fixed AppleScript for System Events, Notes or a browser window. Text only ever goes in as
/// a parameter of a handler, never into the source.
nonisolated final class ScriptRunner: @unchecked Sendable {
    static let shared = ScriptRunner()
    private let queue = DispatchQueue(label: "dev.pujanpatel08.orion.script")

    /// `app` is the name in the message when macOS refuses.
    /// Gives back what the script returned, when that is text.
    @discardableResult
    func run(_ source: String, app: String, handler: String? = nil, parameters: [String] = []) async throws -> String? {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String?, Error>) in
            let once = Once(cont)
            queue.async {
                var err: NSDictionary?
                let script = NSAppleScript(source: source)
                let out: NSAppleEventDescriptor?
                if let handler {
                    out = script?.executeAppleEvent(Self.call(handler, parameters), error: &err)
                } else {
                    out = script?.executeAndReturnError(&err)
                }
                if script != nil, err == nil { once.succeed(out?.stringValue); return }
                let n = (err?[NSAppleScript.errorNumber] as? Int) ?? 0
                once.fail(ActionFailure(message: n == -1743
                    ? "Orion isn't allowed to control \(app). Allow it in Privacy & Security → Automation." : "failed"))
            }
            // Long enough for the owner to answer macOS's first "allow control" question.
            DispatchQueue.global().asyncAfter(deadline: .now() + 20) { once.fail(ActionFailure(message: "timed out")) }
        }
    }

    /// 'ascr'/'psbr': call a handler of the script by name.
    static func call(_ handler: String, _ parameters: [String]) -> NSAppleEventDescriptor {
        func code(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
        let event = NSAppleEventDescriptor(eventClass: code("ascr"), eventID: code("psbr"),
                                           targetDescriptor: .currentProcess(), returnID: -1, transactionID: 0)
        let list = NSAppleEventDescriptor.list()
        for (i, p) in parameters.enumerated() { list.insert(NSAppleEventDescriptor(string: p), at: i + 1) }
        event.setDescriptor(NSAppleEventDescriptor(string: handler.lowercased()), forKeyword: code("snam"))
        event.setDescriptor(list, forKeyword: code("----"))
        return event
    }
}
