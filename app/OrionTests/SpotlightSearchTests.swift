import Testing
import Foundation
@testable import Orion

final class FakeSearch: MetadataSearch {
    var urls: [URL] = []
    var calls: [(query: String, kind: String, days: Int?, scope: URL, limit: Int)] = []
    func search(query: String, kind: String, modifiedWithinDays: Int?, scope: URL, limit: Int) async -> [URL] {
        calls.append((query, kind, modifiedWithinDays, scope, limit))
        return urls
    }
}

@MainActor @Suite struct SpotlightSearchTests {
    @Test func findFilesScopesToHomeAndCapsTen() async throws {
        let home = URL(filePath: "/Users/tester", directoryHint: .isDirectory)
        let s = FakeSearch()
        s.urls = (0..<15).map { URL(filePath: "/Users/tester/Documents/f\($0).pdf") } + [URL(filePath: "/etc/passwd")]
        let runner = SpotlightFiles(search: s, home: home)
        let req = ActionRequest(callId: "c", requestId: "r", tool: "find_files",
                                args: .object(["query": .string("report"), "kind": .string("pdf"), "modified_within_days": .number(7)]),
                                tier: .auto, reason: "ok", summary: "x", tainted: false)
        let out = try await runner.run(req)
        guard case .array(let files)? = out.result["files"] else { Issue.record("no files"); return }
        #expect(files.count == 10)
        #expect(s.calls.first?.scope == home && s.calls.first?.days == 7 && s.calls.first?.kind == "pdf" && s.calls.first?.limit == 10)
        #expect(files.allSatisfy { ($0["path"]?.string ?? "").hasPrefix("/Users/tester") })
    }

    @Test func outsideHomeResultsAreDropped() async throws {
        let s = FakeSearch(); s.urls = [URL(filePath: "/etc/passwd"), URL(filePath: "/Users/tester2/x.txt")]
        let runner = SpotlightFiles(search: s, home: URL(filePath: "/Users/tester", directoryHint: .isDirectory))
        let req = ActionRequest(callId: "c", requestId: "r", tool: "find_files", args: .object(["query": .string("x")]),
                                tier: .auto, reason: "ok", summary: "x", tainted: false)
        let out = try await runner.run(req)
        #expect(out.result["files"] == .array([]))
    }

    @Test func predicateBuilds() {
        let p = SystemMetadataSearch.predicate(query: "tax", kind: "pdf", modifiedWithinDays: 7)
        #expect(p.predicateFormat.contains("kMDItemFSName"))
        #expect(SystemMetadataSearch.predicate(query: "*", kind: "any", modifiedWithinDays: nil).predicateFormat.contains("kMDItemFSName"))
    }

    /// The real NSMetadataQuery, because it throws on predicates that look fine to NSPredicate.
    @Test(arguments: ["", "report"], ["any", "pdf", "image", "document", "folder", "app"])
    func realQueryAcceptsEveryPredicate(query: String, kind: String) async {
        let s = SystemMetadataSearch()
        s.timeout = .milliseconds(50)
        for days in [nil, 7] {
            _ = await s.search(query: query, kind: kind, modifiedWithinDays: days, scope: URL.homeDirectory, limit: 1)
        }
    }
}
