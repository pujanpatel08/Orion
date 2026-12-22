import Testing
import Foundation
@testable import Orion

@Suite struct CardRowsTests {
    func req(_ tool: String, _ args: [String: JSONValue]) -> ActionRequest {
        ActionRequest(callId: "c", requestId: "r", tool: tool, args: .object(args), tier: .confirm, reason: "not_named", summary: "x", tainted: false)
    }

    @Test func longURLShowsTheRealHostOnItsOwnLine() {
        let url = "https://" + String(repeating: "a", count: 300) + "@evil.example/login"
        let rows = CardRows.rows(for: req("open_url", ["url": .string(url)]))
        let host = rows.first { $0.label == "host" }
        #expect(host?.full == "evil.example" && host?.isLong == false)
        #expect(rows.first { $0.label == "url" }?.isLong == true)   // Run waits for "Show all"
    }

    @Test func lookAlikeHostShowsPunycodeAndAWarning() {
        let rows = CardRows.rows(for: req("open_url", ["url": .string("https://\u{0430}pple.com/login")]))
        #expect(rows.first { $0.label == "host" }?.full == "xn--pple-43d.com")
        #expect(rows.first { $0.label == "warning" } != nil)
        let plain = CardRows.rows(for: req("open_url", ["url": .string("https://apple.com/")]))
        #expect(plain.first { $0.label == "warning" } == nil)
    }

    @Test func directionOverrideIsEscaped() {
        let rows = CardRows.rows(for: req("create_reminder", ["title": .string("pay \u{202E}gpj.exe")]))
        #expect(rows.first?.full.contains("\\u{202E}") == true)
        #expect(rows.first?.full.unicodeScalars.contains("\u{202E}") == false)
    }

    @Test func newlinesAndControlsAreEscaped() {
        #expect(CardRows.escape("a\nb\u{7}c") == "a\\u{A}b\\u{7}c")
    }

    @Test func pathShowsTheResolvedPath() {
        let rows = CardRows.rows(for: req("open_file", ["path": .string("~/Documents/notes.txt")])) { _ in "/Users/x/real/target.txt" }
        #expect(rows.first { $0.label == "full path" }?.full == "/Users/x/real/target.txt")
    }

    @Test func everyArgumentIsShown() {
        let rows = CardRows.rows(for: req("set_timer", ["seconds": .number(60), "label": .string("tea")]))
        #expect(rows.map(\.label) == ["label", "seconds"] && rows.last?.full == "60")
    }

    @Test func upperCasePunycodeHostIsWarnedAndShownLowercase() {
        let rows = CardRows.rows(for: req("open_url", ["url": .string("https://XN--PPLE-43D.COM/login")]))
        #expect(rows.first { $0.label == "warning" } != nil)
        #expect(rows.first { $0.label == "host" }?.full == "xn--pple-43d.com")
    }
}
