import Testing
import Foundation
import UniformTypeIdentifiers
@testable import Orion

@Suite struct ActionPolicyTests {
    struct Case: Decodable {
        let tool: String
        let args: JSONValue
        let ownerText: String
        let tainted: Bool
        let expectTier: String
        let expectReason: String
        enum CodingKeys: String, CodingKey {
            case tool, args, tainted
            case ownerText = "owner_text", expectTier = "expect_tier", expectReason = "expect_reason"
        }
    }

    static let now = ISO8601DateFormatter().date(from: "2026-12-21T12:00:00Z")!

    static func cases() throws -> [Case] {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/policy_cases.json")
        return try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
    }

    static func plain(_ p: String) -> FileFacts { FileFacts(resolvedPath: p, isExecutable: false) }

    @Test func fixtureHasEnoughCases() throws {
        #expect(try Self.cases().count >= 40)
    }

    @Test func everyFixtureCaseMatchesTheBrain() throws {
        for c in try Self.cases() {
            let (tier, reason) = ActionPolicy.decide(tool: c.tool, args: c.args, ownerText: c.ownerText,
                                                     tainted: c.tainted, now: Self.now, fileInfo: Self.plain)
            #expect("\(tier)".uppercased() == c.expectTier && reason == c.expectReason,
                    "\(c.tool) \(c.ownerText): got \(tier) \(reason), want \(c.expectTier) \(c.expectReason)")
        }
    }

    @Test func neverCasesHaveNoBypass() throws {
        for c in try Self.cases() where c.expectTier == "NEVER" {
            for tainted in [false, true] {
                let (tier, _) = ActionPolicy.decide(tool: c.tool, args: c.args, ownerText: "\(c.tool) please do it",
                                                    tainted: tainted, now: Self.now, fileInfo: Self.plain)
                #expect(tier == .never)
            }
        }
    }

    @Test func executableBitIsNever() {
        let args: JSONValue = .object(["path": .string("~/Documents/notes")])
        let (tier, reason) = ActionPolicy.decide(tool: "open_file", args: args, ownerText: "open notes", tainted: false,
                                                 now: Self.now) { FileFacts(resolvedPath: $0, isExecutable: true) }
        #expect(tier == .never && reason == "never")
    }

    @Test func symlinkOutOfHomeIsNever() {
        let args: JSONValue = .object(["path": .string("~/Documents/link")])
        let (tier, reason) = ActionPolicy.decide(tool: "open_file", args: args, ownerText: "open link", tainted: false,
                                                 now: Self.now) { _ in FileFacts(resolvedPath: "/etc/hosts", isExecutable: false) }
        #expect(tier == .never && reason == "never")
        let (t2, _) = ActionPolicy.decide(tool: "reveal_file", args: args, ownerText: "show link", tainted: false,
                                          now: Self.now) { _ in FileFacts(resolvedPath: "/etc/hosts", isExecutable: false) }
        #expect(t2 == .never)
    }

    @Test func symlinkNamedLikeATextFileButPointingAtAnAppIsNever() {
        let args: JSONValue = .object(["path": .string("~/Documents/notes.txt")])
        let home = ActionPolicy.home
        for target in [home + "/Tools/x.app", home + "/run/x.command", home + "/Tools/x.app/Contents/Info.plist"] {
            let (tier, reason) = ActionPolicy.decide(tool: "open_file", args: args, ownerText: "open notes", tainted: false,
                                                     now: Self.now) { _ in FileFacts(resolvedPath: target, isExecutable: false) }
            #expect(tier == .never && reason == "never", "\(target)")
        }
    }

    @Test func effectiveTierOnlyRaises() {
        func req(_ t: ActionTier) -> ActionRequest {
            ActionRequest(callId: "c", requestId: "r", tool: "quit_app", args: .object([:]), tier: t, reason: "", summary: "", tainted: false)
        }
        #expect(ActionPolicy.effective(brain: req(.auto), app: .confirm) == .confirm)
        #expect(ActionPolicy.effective(brain: req(.confirm), app: .auto) == .confirm)
        #expect(ActionPolicy.effective(brain: req(.auto), app: .never) == .never)
    }

    @Test func requestDecodesFromTheWire() throws {
        let json = #"{"call_id":"c1","request_id":"r1","tool":"create_event","args":{"title":"x","duration_minutes":30},"tier":"confirm","reason":"not_named","summary":"Add event","tainted":true}"#
        let r = try JSONDecoder().decode(ActionRequest.self, from: Data(json.utf8))
        #expect(r.callId == "c1" && r.tier == .confirm && r.tainted)
        #expect(r.args == .object(["title": .string("x"), "duration_minutes": .number(30)]))
        let n = try BrainNotification.decode(method: "action.run", params: Data(json.utf8))
        #expect(n == .actionRun(r))
        #expect(try BrainNotification.decode(method: "action.cancel", params: Data(#"{"call_id":"c1"}"#.utf8)) == .actionCancel(callId: "c1"))
    }

    @Test func bundleWithCodeIsExecutableAndPlainFolderIsNot() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "orion-bundle-\(UUID().uuidString)", directoryHint: .isDirectory)
        let bundle = root.appending(path: "Thing.plugin", directoryHint: .isDirectory)
        let contents = bundle.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleExecutable": "Thing", "CFBundleIdentifier": "test.orion.thing.\(UUID().uuidString)"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        FileManager.default.createFile(atPath: contents.appending(path: "MacOS/Thing").path, contents: Data("x".utf8),
                                       attributes: [.posixPermissions: 0o755])
        #expect(ActionPolicy.realFileInfo(bundle.path).isExecutable)
        let folder = root.appending(path: "Notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(!ActionPolicy.realFileInfo(folder.path).isExecutable)
    }

    @Test func unknownFileTypeAsksEvenWhenNamed() {
        let args: JSONValue = .object(["path": .string("~/Documents/budget.xyz")])
        let (tier, reason) = ActionPolicy.decide(tool: "open_file", args: args, ownerText: "open budget", tainted: false, now: Self.now) {
            FileFacts(resolvedPath: $0, isExecutable: false, kind: .other)
        }
        #expect(tier == .confirm && reason == "file_type")
    }

    @Test func blockedKindIsNeverEvenWithoutASuffix() {
        let args: JSONValue = .object(["path": .string("~/Documents/shortcut")])
        let (tier, reason) = ActionPolicy.decide(tool: "open_file", args: args, ownerText: "open shortcut", tainted: false, now: Self.now) {
            FileFacts(resolvedPath: $0, isExecutable: false, kind: .blocked)
        }
        #expect(tier == .never && reason == "never")
    }

    @Test func fileTypeAllowlist() {
        import_(.pdf, .allowed); import_(.png, .allowed); import_(.plainText, .allowed); import_(.mp3, .allowed)
        import_(.mpeg4Movie, .allowed); import_(.rtf, .allowed); import_(.spreadsheet, .allowed)
        import_(UTType("com.microsoft.word.doc"), .allowed)
        import_(UTType("org.openxmlformats.wordprocessingml.document"), .allowed)
        import_(UTType("com.apple.iwork.pages.sffpages"), .allowed)
        import_(UTType("com.apple.internet-location"), .blocked)
        import_(UTType("com.apple.web-internet-location"), .blocked)
        import_(.shellScript, .blocked); import_(.unixExecutable, .blocked); import_(.application, .blocked)
        import_(.diskImage, .blocked); import_(UTType("com.apple.installer-package-archive"), .blocked)
        import_(.pythonScript, .blocked)
        import_(.swiftSource, .other); import_(.zip, .other); import_(.json, .other)
        import_(nil, .other)
    }

    private func import_(_ t: UTType?, _ want: FileKind, line: UInt = #line) {
        #expect(FileTypes.classify(t, isDirectory: false) == want, "\(String(describing: t?.identifier))")
    }

    @Test func folderIsAFolder() {
        #expect(FileTypes.classify(.folder, isDirectory: true) == .folder)
    }

    @Test func realFileInfoClassifiesAFileOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "orion-kind-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let txt = dir.appending(path: "a.txt"), loc = dir.appending(path: "b.ftploc")
        try "x".write(to: txt, atomically: true, encoding: .utf8)
        try "x".write(to: loc, atomically: true, encoding: .utf8)
        #expect(ActionPolicy.realFileInfo(txt.path).kind == .allowed)
        #expect(ActionPolicy.realFileInfo(dir.path).kind == .folder)
        #expect(ActionPolicy.realFileInfo(loc.path).kind != .allowed)
    }
}
