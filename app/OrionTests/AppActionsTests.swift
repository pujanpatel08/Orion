import Testing
import Foundation
@testable import Orion

final class FakeWorkspace: Workspace {
    var apps: [AppInfo] = [AppInfo(name: "Spotify", url: URL(filePath: "/Applications/Spotify.app")),
                           AppInfo(name: "Calculator", url: URL(filePath: "/System/Applications/Calculator.app")),
                           AppInfo(name: "Safari", url: URL(filePath: "/Applications/Safari.app"))]
    var runningApps: [RunningAppInfo] = [RunningAppInfo(name: "Xcode", pid: 11, bundleID: "com.apple.dt.Xcode"),
                                         RunningAppInfo(name: "Finder", pid: 12, bundleID: "com.apple.finder"),
                                         RunningAppInfo(name: "Orion", pid: 13, bundleID: "dev.example.orion")]
    var opened: [URL] = []
    var openedApps: [URL] = []
    var revealed: [URL] = []
    var terminated: [Int32] = []
    var quitsForReal = true
    var openResult = true
    func installedApps() -> [AppInfo] { apps }
    func running() -> [RunningAppInfo] { runningApps }
    func openApp(_ url: URL) async throws { openedApps.append(url) }
    func open(_ url: URL) -> Bool { opened.append(url); return openResult }
    func reveal(_ url: URL) { revealed.append(url) }
    func terminate(pid: Int32) -> Bool {
        terminated.append(pid)
        if quitsForReal { runningApps.removeAll { $0.pid == pid } }
        return true
    }
}

@MainActor @Suite struct AppActionsTests {
    func req(_ tool: String, _ args: [String: JSONValue]) -> ActionRequest {
        ActionRequest(callId: "c", requestId: "r", tool: tool, args: .object(args), tier: .auto, reason: "named", summary: "x", tainted: false)
    }

    func make(_ ws: FakeWorkspace = FakeWorkspace(), facts: @escaping (String) -> FileFacts = { FileFacts(resolvedPath: $0, isExecutable: false) }) -> AppActions {
        AppActions(workspace: ws, fileInfo: facts, sleep: { _ in }, ownBundleID: "dev.example.orion")
    }

    @Test func openAppFuzzyMatch() async throws {
        let ws = FakeWorkspace()
        _ = try await make(ws).run(req("open_app", ["name": .string("spotfy")]))
        #expect(ws.openedApps == [URL(filePath: "/Applications/Spotify.app")])
    }

    @Test func showDashboardOnlyBringsTheRunningObsidianForward() async throws {
        let ws = FakeWorkspace()
        await #expect(throws: ActionFailure.self) { _ = try await make(ws).run(req("show_dashboard", [:])) }
        #expect(ws.openedApps.isEmpty)
        let url = URL(filePath: "/Applications/Obsidian.app")
        ws.runningApps.append(RunningAppInfo(name: "Obsidian", pid: 14, bundleID: "md.obsidian", url: url))
        _ = try await make(ws).run(req("show_dashboard", [:]))
        #expect(ws.openedApps == [url])
    }

    @Test func openAppPrefixAndExact() async throws {
        let ws = FakeWorkspace()
        let a = make(ws)
        _ = try await a.run(req("open_app", ["name": .string("calc")]))
        _ = try await a.run(req("open_app", ["name": .string("SAFARI.app")]))
        #expect(ws.openedApps.map(\.lastPathComponent) == ["Calculator.app", "Safari.app"])
    }

    @Test func openAppNotFoundListsClosest() async {
        do {
            _ = try await make().run(req("open_app", ["name": .string("Zzzzzzzzzz")]))
            Issue.record("should have failed")
        } catch let f as ActionFailure {
            #expect(f.message == "no such app")
            guard case .array(let names)? = f.details?["closest"] else { Issue.record("no closest"); return }
            #expect(names.count == 3)
        } catch { Issue.record("wrong error") }
    }

    @Test func quitNeverForceTerminates() async throws {
        let ws = FakeWorkspace()
        let out = try await make(ws).run(req("quit_app", ["name": .string("xcode")]))
        #expect(ws.terminated == [11])
        #expect(out.result["quit"]?.string == "Xcode")
    }

    @Test func quitStillRunningSaysItMayBeWaiting() async throws {
        let ws = FakeWorkspace(); ws.quitsForReal = false
        let out = try await make(ws).run(req("quit_app", ["name": .string("Xcode")]))
        #expect(out.result["message"]?.string == "asked Xcode to quit; it may be waiting for you to save")
        #expect(ws.terminated == [11])  // asked once, never forced
    }

    @Test func quitRefusesProtectedAppsEvenWhenFuzzyMatched() async {
        let ws = FakeWorkspace()
        for name in ["Finde", "Orio", "Finder"] {
            do { _ = try await make(ws).run(req("quit_app", ["name": .string(name)])); Issue.record("quit \(name)") }
            catch let f as ActionFailure { #expect(f.message == "not allowed") }
            catch { Issue.record("wrong error") }
        }
        #expect(ws.terminated.isEmpty)
    }

    @Test func openURLOnlyHTTP() async throws {
        let ws = FakeWorkspace()
        _ = try await make(ws).run(req("open_url", ["url": .string("https://example.com/a")]))
        #expect(ws.opened == [URL(string: "https://example.com/a")!])
        do { _ = try await make(ws).run(req("open_url", ["url": .string("file:///etc/hosts")])); Issue.record("opened file url") }
        catch {}
        #expect(ws.opened.count == 1)
    }

    @Test func openFileRefusesExecutable() async {
        let ws = FakeWorkspace()
        let a = make(ws) { FileFacts(resolvedPath: $0, isExecutable: true) }
        do { _ = try await a.run(req("open_file", ["path": .string("~/Documents/thing")])); Issue.record("opened") }
        catch let f as ActionFailure { #expect(f.message == "not allowed") } catch {}
        let b = make(ws) { FileFacts(resolvedPath: $0, isExecutable: false, kind: .blocked) }
        do { _ = try await b.run(req("open_file", ["path": .string("~/Documents/site")])); Issue.record("opened") }
        catch {}
        #expect(ws.opened.isEmpty)
    }

    @Test func openFileOpensTheResolvedPathItChecked() async throws {
        let ws = FakeWorkspace()
        let resolved = ActionPolicy.home + "/Library"   // exists on every Mac
        let a = make(ws) { _ in FileFacts(resolvedPath: resolved, isExecutable: false) }
        _ = try await a.run(req("open_file", ["path": .string("~/Documents/link.txt")]))
        #expect(ws.opened == [URL(filePath: resolved)])
    }

    @Test func openFolderRevealsIt() async throws {
        let ws = FakeWorkspace()
        let home = ActionPolicy.home
        let a = make(ws) { _ in FileFacts(resolvedPath: home, isExecutable: false, kind: .folder) }
        _ = try await a.run(req("open_file", ["path": .string("~/")]))
        #expect(ws.revealed == [URL(filePath: home)] && ws.opened.isEmpty)
    }

    @Test func revealFile() async throws {
        let ws = FakeWorkspace()
        let home = ActionPolicy.home
        let a = make(ws) { _ in FileFacts(resolvedPath: home, isExecutable: false) }
        _ = try await a.run(req("reveal_file", ["path": .string("~")]))
        #expect(ws.revealed.count == 1)
    }

    @Test func missingFileFails() async {
        let a = make { FileFacts(resolvedPath: $0 + "-nope", isExecutable: false) }
        do { _ = try await a.run(req("reveal_file", ["path": .string("~/Documents/nothing-here-\(UUID().uuidString)")])); Issue.record("ok") }
        catch let f as ActionFailure { #expect(f.message == "no such file") } catch {}
    }

    @Test func distance() {
        #expect(AppNameMatch.distance("kitten", "sitting") == 3)
        #expect(AppNameMatch.resolve("zzz", among: ["Alpha"]) == .missing(closest: ["Alpha"]))
    }
}
