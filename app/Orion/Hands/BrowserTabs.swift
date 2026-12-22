import Foundation

/// close_tab: closes one browser tab, by site or page name, or the tab in front when none is named.
/// The answer never carries a page's address or title.
final class BrowserTabs: ActionRunner {
    let tools: Set<String> = ["close_tab"]
    private let scripter: any BrowserScripting

    init(scripter: any BrowserScripting) { self.scripter = scripter }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        let site = (req.args["site"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let wanted = req.args["browser"]?.string
        let browsers = scripter.running().filter { wanted == nil || $0.rawValue == wanted }
        guard !browsers.isEmpty else { throw ActionFailure(message: "no browser is open") }
        do {
            for b in browsers {
                guard let tab = Self.pick(try await scripter.tabs(b), site: site) else { continue }
                try await scripter.close(tab, in: b)
                return RunOutcome(result: .object(["done": .bool(true)]), undo: nil)
            }
        } catch let e as BrowserScriptError {
            throw Self.failure(e)
        }
        throw ActionFailure(message: "no such tab")
    }

    /// `tabs` come windows front to back. A match by address beats one by title; among those, a tab
    /// in view wins, then the newest (rightmost) tab of the frontmost window that has one.
    nonisolated static func pick(_ tabs: [BrowserTab], site: String) -> BrowserTab? {
        guard !site.isEmpty else { return tabs.first(where: \.isActive) }
        for matches in [tabs.filter { hostMatches($0.url, site) }, tabs.filter { titleMatches($0.title, site) }] {
            if let shown = matches.first(where: \.isActive) { return shown }
            if let w = matches.first?.windowID { return matches.last { $0.windowID == w } }
        }
        return nil
    }

    /// "youtube" is www.youtube.com, "github.com" is github.com and gist.github.com.
    nonisolated static func hostMatches(_ url: String, _ site: String) -> Bool {
        guard let host = URL(string: url)?.host()?.lowercased() else { return false }
        let q = site.lowercased().filter { !$0.isWhitespace }
        if q.contains(".") { return host == q || host.hasSuffix("." + q) || host == "www." + q }
        return host.split(separator: ".").dropLast().contains { $0 == q }
    }

    /// The name as whole words of the title.
    nonisolated static func titleMatches(_ title: String, _ site: String) -> Bool {
        func words(_ s: String) -> String {
            " " + s.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " "
        }
        let q = words(site)
        return q.count > 2 && words(title).contains(q)
    }

    static func failure(_ e: BrowserScriptError) -> ActionFailure {
        switch e {
        case .notAuthorised(let b):
            ActionFailure(message: "Orion isn't allowed to control \(b.displayName). Allow it in Privacy & Security → Automation.")
        case .timedOut: ActionFailure(message: "the browser didn't answer")
        case .failed: ActionFailure(message: "failed")
        }
    }
}
