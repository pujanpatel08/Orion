import Testing
import Foundation
@testable import Orion

@MainActor @Suite struct FoldersAndRepeatingTests {
    func temp() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appending(path: "orion-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func req(_ tool: String, _ args: [String: JSONValue] = [:]) -> ActionRequest {
        ActionRequest(callId: "c", requestId: "r", tool: tool, args: .object(args), tier: .auto, reason: "named", summary: "x", tainted: false)
    }

    @Test func ranksTheOwnersFolderFirst() {
        let home = URL(filePath: "/Users/t", directoryHint: .isDirectory)
        let urls = ["/Users/t/Code/app/node_modules/taxes", "/Users/t/Library/Caches/taxes", "/Users/t/Documents/taxes 2025", "/Users/t/Code/app/taxes",
                    "/Users/t/Documents/Taxes", "/Users/t/.x/taxes", "/Users/t/Library/Mobile Documents/com~apple~CloudDocs/Taxes"].map { URL(filePath: $0) }
        #expect(Folders.rank(urls, query: "taxes", home: home).map(\.path) == [
            "/Users/t/Documents/Taxes", "/Users/t/Code/app/taxes", "/Users/t/Library/Mobile Documents/com~apple~CloudDocs/Taxes", "/Users/t/Documents/taxes 2025"])
    }

    @Test func findsProjectsButNotTheirInsides() async throws {
        let home = try temp(); defer { try? FileManager.default.removeItem(at: home) }
        for p in ["Developer/Projects/Garden/.git", "Developer/Projects/Garden/sub/.git", "Developer/Projects/Notes", "Developer/tool/.git", "Developer/empty/x", "Developer/Archive/Shop/backend", "Documents/secret/.git"] {
            try FileManager.default.createDirectory(at: home.appending(path: p), withIntermediateDirectories: true)
        }
        #expect(Folders.projects(home: home).map(\.lastPathComponent).sorted() == ["Garden", "Notes", "Shop", "tool"])
        let out = try await SpotlightFiles(search: FakeSearch(), home: home).run(req("find_files", ["kind": .string("project")]))
        guard case .array(let files)? = out.result["files"] else { Issue.record("no files"); return }
        #expect(files.count == 4)
    }

    @Test func aNamedFolderOpensAfterTheSearchButAFileAsks() async throws {
        let rig = try ExecRig(runner: FakeRunner(tools: ["find_files", "open_file"]))
        rig.runner.outcome = RunOutcome(result: .object(["files": .array([.string("x")])]), undo: nil)
        let docs = NSHomeDirectory() + "/Library"   // any real folder
        rig.turn = ("open my library project", .typed)
        await rig.executor.handle(rig.req("find_files", ["kind": .string("project")], id: "c1"))
        await rig.executor.handle(rig.req("open_file", ["path": .string(docs)], id: "c2"))
        #expect(rig.runner.ran.count == 2 && rig.confirm.pending == nil)
        for (words, args, tainted) in [("open my garden project", docs, false), ("open my library project", docs, true),
                                       ("open my missing notes file", NSHomeDirectory() + "/missing notes.txt", false)] {
            rig.turn = (words, .typed)
            let task = Task { await rig.executor.handle(rig.req("open_file", ["path": .string(args)], tainted: tainted, id: UUID().uuidString)) }
            await rig.waitForPending()
            #expect(rig.confirm.pending != nil, "\(words)")
            rig.confirm.click(.no)
            await task.value
        }
        #expect(rig.runner.ran.count == 2)
    }

    @Test func folderSearchLooksWiderAndJoinsWords() async throws {
        let s = FakeSearch()
        _ = try await SpotlightFiles(search: s, home: URL(filePath: "/Users/t")).run(req("find_files", ["kind": .string("folder"), "query": .string("garden plan")]))
        #expect(s.calls.first?.query == "garden*plan" && s.calls.first?.limit == SpotlightFiles.folderPool)
    }

    @Test func repeatsUntilStoppedAndSurvivesARestart() async throws {
        let dir = try temp(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "repeating.json")
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .gmt
        var t = cal.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: 12))!
        var said: [HeadsUp.Alert] = [], busy = false
        func make() -> Repeating { Repeating(file: file, isBusy: { busy }, now: { t }, calendar: cal) { said.append($0) } }
        let a = make()
        let out = try await a.run(req("repeat_reminder", ["text": .string("drink water"), "minutes": .number(120)]))
        a.check(); #expect(said.isEmpty)
        t += 7200; busy = true; a.check(); #expect(said.isEmpty)
        busy = false; a.check(); a.check()
        #expect(said == [.init(line: "Reminder: drink water.", aloud: true)])

        let b = make()   // restarted, after a night asleep: once, and quietly
        t += 7200 * 5 + 60; b.check(); b.check()
        #expect(said.count == 2 && said[1].aloud == false && b.items[0].next > t && b.items[0].next.timeIntervalSince(t) <= 7200)

        _ = try await b.run(req("repeat_reminder", ["text": .string("Drink water"), "minutes": .number(60)]))
        #expect(b.items.count == 1 && b.items[0].minutes == 60)
        _ = try await b.run(req("stop_repeating", ["id": .string(b.items[0].id)]))
        #expect(b.items.isEmpty && make().items.isEmpty)
        await #expect(throws: ActionFailure(message: "no such reminder")) { _ = try await b.run(req("stop_repeating", ["id": .string("zz")])) }

        _ = try await b.run(req("repeat_reminder", ["text": .string("stretch"), "minutes": .number(30)]))
        try await b.invert(UndoRecord(id: "u", summary: "", kind: .stopRepeating, payload: .object(["id": .string(b.items[0].id)])))
        #expect(b.items.isEmpty && out.undo?.kind == .stopRepeating)
    }
}
