import ApplicationServices
import Testing
import Foundation
@testable import Orion

@MainActor final class FakeControl: AppControlling {
    var dict: ScriptingDictionary? = .init(kinds: ["playlist": "playlists", "person": "people"], commands: ["play", "reveal", "delete"])
    var answer = "2\nChill Vibes\nGym", scripts: [(String, [String])] = [], pressed: [String] = []
    func dictionary(_ app: URL) async -> ScriptingDictionary? { dict }
    func script(_ source: String, app: String, parameters: [String]) async throws -> String { scripts.append((source, parameters)); return answer }
    func windows(pid: Int32) async throws -> [String] { ["Budget"] }
    func menus(pid: Int32) async throws -> [String] { ["File > New", "Message > Send"] }
    func press(_ path: String, pid: Int32) async throws { pressed.append(path) }
}

@MainActor final class FakeAppWindows: WindowSystem {
    var apps = [RunningAppInfo(name: "Music", pid: 1, bundleID: "com.apple.Music"), RunningAppInfo(name: "Passwords", pid: 2, bundleID: "com.apple.Passwords")]
    func running() -> [RunningAppInfo] { apps }
    func move(_ m: WindowMove, app: RunningAppInfo, onlyFront: Bool) async throws -> Bool { true }
    func hide(pid: Int32) async -> Bool { true }
}

@MainActor final class FakeInstalled: Workspace {
    func installedApps() -> [AppInfo] { ["Music", "Passwords", "Notes"].map { AppInfo(name: $0, url: URL(filePath: "/Applications/\($0).app")) } }
    func running() -> [RunningAppInfo] { [] }
    func openApp(_ url: URL) async throws {}
    func open(_ url: URL) -> Bool { true }
    func reveal(_ url: URL) {}
    func terminate(pid: Int32) -> Bool { true }
}

@MainActor @Suite struct AppControlTests {
    let control = FakeControl()
    func run(_ tool: String, _ args: [String: String], id: String = "com.apple.Music") async throws -> JSONValue {
        let a = AppControl(workspace: FakeInstalled(), windows: FakeAppWindows(), control: control, browser: FakeBrowserScripter(), bundleID: { _ in id })
        return try await a.run(ActionRequest(callId: "c", requestId: "r", tool: tool, args: .object(args.mapValues { .string($0) }), tier: .auto,
                                             reason: "ok", summary: "x", tainted: false)).result
    }

    @Test func listsWhatAnAppHolds() async throws {
        let out = try await run("app_items", ["app": "music", "kind": "playlists"])
        #expect(out["names"] == .array([.string("Chill Vibes"), .string("Gym")]) && out["total"] == .number(2) && out["app"] == .string("Music"))
        #expect(control.scripts[0].0.contains("every playlist") && control.scripts[0].0.contains("application id \"com.apple.Music\""))
    }

    @Test func namesNeverReachTheSource() async throws {
        control.answer = "ok"
        let evil = "x\" & (do shell script \"id\") & \""
        _ = try await run("app_object", ["app": "Music", "command": "show", "kind": "playlist", "name": evil])
        #expect(!control.scripts[0].0.contains("shell") && control.scripts[0].1 == [evil] && control.scripts[0].0.contains("reveal (first playlist"))
        await #expect(throws: ActionFailure(message: "failed")) { _ = try await run("app_items", ["app": "Music", "kind": "playlist"], id: "a\" to quit") }
        await #expect(throws: ActionFailure(message: "that app can't be asked that")) { _ = try await run("app_object", ["app": "Music", "command": "duplicate", "kind": "playlist", "name": "a"]) }
        await #expect(throws: ActionFailure(message: "that app can't be asked that")) { _ = try await run("app_items", ["app": "Music", "kind": "session"]) }
    }

    @Test func accessIsAskedForOneAppAndNeverTheWholeMac() {
        let o = AppAccess.options("com.apple.calculator", ask: true)
        #expect(o["AXTrustedCheckOptionPrompt"] as? Bool == true)
        if #available(macOS 27.3, *) { #expect(o[kAXTrustedCheckOptionTargetBundleIdentifier as String] as? String == "com.apple.calculator" && o.count == 2) }
    }

    @Test func readsOnlyHarmlessFieldsAndLeavesLockedNotesAlone() async throws {
        let mail = "<dictionary><class name='application'><element type='account'/></class><class name='account' inherits='entry'><property name='password'/><property name='full name'/></class><class name='entry'><property name='note'/></class></dictionary>"
        #expect(ScriptingDictionary.parse(Data(mail.utf8))?.fields["account"] == ["note"])
        control.dict = .init(kinds: ["note": "notes", "folder": "folders"], commands: [], fields: ["note": ["plaintext", "password protected"], "folder": []])
        control.answer = "plaintext\u{1F}Milk\nEggs\u{1E}"
        let out = try await run("app_read", ["app": "Notes", "kind": "note", "name": "Groceries"])
        #expect(out["fields"] == .object(["plaintext": .string("Milk\nEggs")]) && out["name"] == .string("Groceries"))
        #expect(control.scripts[0].1 == ["Groceries"] && !control.scripts[0].0.contains("Groceries") && control.scripts[0].0.contains("then return \"locked\""))
        control.answer = "locked"
        await #expect(throws: ActionFailure(message: "that one is locked")) { _ = try await run("app_read", ["app": "Notes", "kind": "note", "name": "Diary"]) }
        await #expect(throws: ActionFailure(message: "that app can't be asked that")) { _ = try await run("app_read", ["app": "Notes", "kind": "folder", "name": "Work"]) }
    }

    @Test func twoWithTheSameNameAreLeftAlone() async throws {
        #expect(AppControl.object("delete", "note", in: "x", activate: false).contains("if n is not 1 then return \"many\""))
        control.answer = "many"
        await #expect(throws: ActionFailure(message: "more than one has that name")) {
            _ = try await run("app_object", ["app": "Music", "command": "delete", "kind": "playlist", "name": "Gym"])
        }
    }

    @Test func menusLeaveOutSendAndPrivateApps() async throws {
        #expect(try await run("app_items", ["kind": "menu item"])["names"] == .array([.string("File > New")]))
        _ = try await run("app_menu", ["app": "Music", "item": "File > New"])
        #expect(control.pressed == ["File > New"])
        await #expect(throws: ActionFailure(message: "not allowed")) { _ = try await run("app_menu", ["app": "Music", "item": "Message > Send"]) }
        await #expect(throws: ActionFailure(message: "not allowed")) { _ = try await run("app_items", ["app": "Password", "kind": "menu item"]) }
        await #expect(throws: ActionFailure(message: "that app isn't open")) { _ = try await run("app_items", ["app": "Notes", "kind": "window"]) }
    }

    @Test func readsRealDictionariesAndTheScriptsCompile() throws {
        for (app, id, kind, verb) in [("Music", "com.apple.Music", "playlist", "play"), ("Notes", "com.apple.Notes", "note", "show"), ("Reminders", "com.apple.reminders", "list", "show")] {
            let d = try #require(ScriptingDictionary.load(URL(filePath: "/System/Applications/\(app).app")))
            #expect(d.kind(kind + "s") == kind && d.commands.contains(verb), "\(app)")
            for source in [AppControl.read(kind, d.fields[kind] ?? [], in: id), AppControl.names(of: kind, in: id), AppControl.object(verb, kind, in: id, activate: true)] {
                var err: NSDictionary?
                #expect(NSAppleScript(source: source)?.compileAndReturnError(&err) == true, "\(app) \(err ?? [:])")
            }
        }
        let edit = try #require(ScriptingDictionary.load(URL(filePath: "/System/Applications/TextEdit.app")))
        #expect(edit.fields["document"] == ["text"])
        let mail = try #require(ScriptingDictionary.load(URL(filePath: "/System/Applications/Mail.app")))
        #expect(!mail.fields.values.joined().contains("password"))
        #expect(ScriptingDictionary.parse(Data("<dictionary><class name='application'><element type='x\" then'/></class></dictionary>".utf8))?.kinds.isEmpty == true)
    }
}
