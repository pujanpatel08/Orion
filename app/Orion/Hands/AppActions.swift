import Foundation

/// App-name matching: exact (ignoring case and a trailing .app), then whole words of the name ("chrome"
/// is Google Chrome), then a prefix, then a small typo. A typo keeps the first letter and allows two
/// edits from six letters up, one in five, none in fewer: "Chrome" is two edits from "Home" and must never open it.
/// Not found gives the three closest names.
nonisolated enum AppNameMatch {
    enum Result: Equatable {
        case found(Int)
        case missing(closest: [String])
    }

    static func resolve(_ query: String, among names: [String]) -> Result {
        var q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.hasSuffix(".app") { q = String(q.dropLast(4)) }
        let lowered = names.map { $0.lowercased() }
        if let i = lowered.firstIndex(of: q) { return .found(i) }
        func words(_ s: String) -> [Substring] { s.split { !$0.isLetter && !$0.isNumber } }
        let asked = words(q)
        let worded = lowered.indices.filter { i in !asked.isEmpty && asked.allSatisfy(words(lowered[i]).contains) }
        if let best = worded.min(by: { lowered[$0].count < lowered[$1].count }) { return .found(best) }
        let prefixed = lowered.indices.filter { lowered[$0].hasPrefix(q) }
        if !q.isEmpty, let best = prefixed.min(by: { lowered[$0].count < lowered[$1].count }) { return .found(best) }
        let dist = lowered.map { distance(q, $0) }
        let close = dist.indices.filter { lowered[$0].first == q.first && dist[$0] <= (q.count >= 6 ? 2 : q.count == 5 ? 1 : 0) }
        if let i = close.min(by: { dist[$0] < dist[$1] }) { return .found(i) }
        let closest = names.indices.sorted { dist[$0] < dist[$1] }.prefix(3).map { names[$0] }
        return .missing(closest: Array(closest))
    }

    /// Levenshtein distance.
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a.unicodeScalars), b = Array(b.unicodeScalars)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }
}

/// open_app, quit_app, open_url, open_file, reveal_file, show_dashboard. Files are checked once and the checked,
/// symlink-resolved path is the one that gets opened.
final class AppActions: ActionRunner {
    let tools: Set<String> = ["open_app", "quit_app", "open_url", "open_file", "reveal_file", "show_dashboard"]

    private let workspace: any Workspace
    private let fileInfo: (String) -> FileFacts
    private let sleep: (Duration) async -> Void
    private let ownBundleID: String?

    init(workspace: any Workspace, fileInfo: @escaping (String) -> FileFacts = ActionPolicy.realFileInfo,
         sleep: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         ownBundleID: String? = Bundle.main.bundleIdentifier) {
        self.workspace = workspace
        self.fileInfo = fileInfo
        self.sleep = sleep
        self.ownBundleID = ownBundleID
    }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        switch req.tool {
        case "open_app": return try await openApp(req.args["name"]?.string ?? "")
        case "quit_app": return try await quitApp(req.args["name"]?.string ?? "")
        case "show_dashboard": return try await showDashboard()
        case "open_url": return try openURL(req.args["url"]?.string ?? "")
        case "open_file": return try openPath(req.args["path"]?.string ?? "", tool: "open_file")
        default: return try openPath(req.args["path"]?.string ?? "", tool: "reveal_file")
        }
    }

    private func openApp(_ name: String) async throws -> RunOutcome {
        let apps = workspace.installedApps()
        switch AppNameMatch.resolve(name, among: apps.map(\.name)) {
        case .found(let i):
            try await workspace.openApp(apps[i].url)
            return RunOutcome(result: .object(["opened": .string(apps[i].name)]), undo: nil)
        case .missing(let closest):
            throw ActionFailure(message: "no such app", details: .object(["closest": .array(closest.map { .string($0) })]))
        }
    }

    /// Brings the running Obsidian forward when its dashboard waits for a click. It takes no name, so it can open nothing else.
    private func showDashboard() async throws -> RunOutcome {
        guard let url = workspace.running().first(where: { $0.bundleID == "md.obsidian" })?.url else {
            throw ActionFailure(message: "no such app")
        }
        try await workspace.openApp(url)
        return RunOutcome(result: .object([:]), undo: nil)
    }

    private func quitApp(_ name: String) async throws -> RunOutcome {
        let running = workspace.running()
        switch AppNameMatch.resolve(name, among: running.map(\.name)) {
        case .found(let i):
            let app = running[i]
            // The policy checked the name the model gave; "Finde" fuzzy-matches Finder, so check again.
            if ActionPolicy.protectedApps.contains(app.name.lowercased()) || (app.bundleID != nil && app.bundleID == ownBundleID) {
                throw ActionFailure(message: "not allowed")
            }
            guard workspace.terminate(pid: app.pid) else { throw ActionFailure(message: "failed") }
            for _ in 0..<30 {
                await sleep(.milliseconds(100))
                if !workspace.running().contains(where: { $0.pid == app.pid }) {
                    return RunOutcome(result: .object(["quit": .string(app.name)]), undo: nil)
                }
            }
            return RunOutcome(result: .object(["message": .string("asked \(app.name) to quit; it may be waiting for you to save")]), undo: nil)
        case .missing(let closest):
            throw ActionFailure(message: "no such app", details: .object(["closest": .array(closest.map { .string($0) })]))
        }
    }

    private func openURL(_ raw: String) throws -> RunOutcome {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: s), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw ActionFailure(message: "not allowed")
        }
        guard workspace.open(url) else { throw ActionFailure(message: "failed") }
        return RunOutcome(result: .object(["opened": .string(url.host() ?? "page")]), undo: nil)
    }

    private func openPath(_ path: String, tool: String) throws -> RunOutcome {
        let expanded = ActionPolicy.normpath(ActionPolicy.expanduser(path))
        let facts = fileInfo(expanded)  // one look; the same facts decide and name the path to open
        if ActionPolicy.blockedReason(tool: tool, path: path, facts: facts) != nil { throw ActionFailure(message: "not allowed") }
        guard let resolved = facts.resolvedPath, FileManager.default.fileExists(atPath: resolved) else {
            throw ActionFailure(message: "no such file")
        }
        let url = URL(filePath: resolved)
        if tool == "reveal_file" || facts.kind == .folder {
            workspace.reveal(url)
        } else if !workspace.open(url) {
            throw ActionFailure(message: "failed")
        }
        return RunOutcome(result: .object(["opened": .string(url.lastPathComponent)]), undo: nil)
    }
}
