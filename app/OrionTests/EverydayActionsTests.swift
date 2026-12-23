import Foundation
import Testing
@testable import Orion

private func req(_ tool: String, _ args: [String: JSONValue]) -> ActionRequest {
    ActionRequest(callId: "c", requestId: "r", tool: tool, args: .object(args), tier: .auto, reason: "named", summary: "x", tainted: false)
}

private func message(_ body: () async throws -> Void) async -> String? {
    do { try await body(); return nil } catch let f as ActionFailure { return f.message } catch { return "other" }
}

@Suite struct AppNameMatchTests {
    let apps = ["Home", "Google Chrome", "Spotify", "Notes", "Mail", "Maps", "Microsoft Word", "Calculator", "Messages"]

    private func match(_ q: String, _ names: [String]? = nil) -> String? {
        let n = names ?? apps
        if case .found(let i) = AppNameMatch.resolve(q, among: n) { return n[i] }
        return nil
    }

    /// Build 78 opened Home every time the owner said "Chrome".
    @Test func chromeIsNeverHome() {
        #expect(match("Chrome") == "Google Chrome")
        #expect(match("chrome") == "Google Chrome")
        #expect(match("Chrome", ["Home", "Notes"]) == nil)
    }

    @Test(arguments: [("word", "Microsoft Word"), ("spotfy", "Spotify"), ("calc", "Calculator"), ("home", "Home"), ("note", "Notes"), ("mesages", "Messages")])
    func names(q: String, app: String) { #expect(match(q) == app) }

    @Test(arguments: ["Mars", "Tome", "Rail", "Zoom", ""])
    func nearMissesOpenNothing(q: String) { #expect(match(q) == nil) }
}

final class FakeWindows: WindowSystem {
    var apps = [RunningAppInfo(name: "Google Chrome", pid: 1, bundleID: "com.google.Chrome"), RunningAppInfo(name: "Notes", pid: 2, bundleID: "com.apple.Notes")]
    var log: [String] = []
    var exact = true
    var error: WindowError?
    func running() -> [RunningAppInfo] { apps }
    func move(_ m: WindowMove, app: RunningAppInfo, onlyFront: Bool) async throws -> Bool {
        if let error { throw error }
        log.append("\(m.rawValue) \(app.name)\(onlyFront ? " front" : "")")
        return exact
    }
    func hide(pid: Int32) async -> Bool { log.append("hide \(pid)"); return true }
}

@MainActor @Suite struct WindowActionsTests {
    @Test func minimizesTheNamedAppAndTheFrontOne() async throws {
        let w = FakeWindows(), a = WindowActions(system: w)
        _ = try await a.run(req("window", ["action": .string("minimize"), "app": .string("chrome")]))
        _ = try await a.run(req("window", ["action": .string("left"), "app": .string("")]))
        _ = try await a.run(req("window", ["action": .string("minimize_all")]))
        #expect(w.log == ["minimize Google Chrome", "left Google Chrome front", "hide 1", "hide 2"])
    }

    @Test func saysWhenItCouldOnlyHide() async throws {
        let w = FakeWindows(); w.exact = false
        let out = try await WindowActions(system: w).run(req("window", ["action": .string("minimize"), "app": .string("Notes")]))
        #expect(out.result["hidden"] == .bool(true))
    }

    @Test func failuresAreFixedWords() async {
        let w = FakeWindows(), a = WindowActions(system: w)
        #expect(await message { _ = try await a.run(req("window", ["action": .string("minimize"), "app": .string("Slack")])) } == "no such app")
        w.error = .needsAccessibility
        #expect(await message { _ = try await a.run(req("window", ["action": .string("left"), "app": .string("Notes")])) } == WindowActions.needsAccessibility)
    }

    @Test func frames() {
        let s = CGRect(x: 0, y: 25, width: 1000, height: 700)
        #expect(WindowMove.left.frame(in: s, window: .zero) == CGRect(x: 0, y: 25, width: 500, height: 700))
        #expect(WindowMove.right.frame(in: s, window: .zero) == CGRect(x: 500, y: 25, width: 500, height: 700))
        #expect(WindowMove.center.frame(in: s, window: CGSize(width: 400, height: 300)) == CGRect(x: 300, y: 225, width: 400, height: 300))
        #expect(WindowMove.minimize.frame(in: s, window: .zero) == nil)
    }
}

nonisolated final class FakeWeb: WebFetching, @unchecked Sendable {
    var replies: [String: String] = [:]
    private(set) var asked: [URL] = []
    private let lock = NSLock()
    func get(_ url: URL) async throws -> Data {
        lock.withLock { asked.append(url) }
        guard let r = replies.first(where: { url.absoluteString.contains($0.key) })?.value else { throw URLError(.notConnectedToInternet) }
        return Data(r.utf8)
    }
}

final class FakeLocation: Locating {
    func here() async throws -> Coordinates { Coordinates(latitude: 12.3456, longitude: -65.4321) }
}

@MainActor @Suite struct WebActionsTests {
    let web = FakeWeb(), ws = FakeWorkspace()
    var actions: WebActions { WebActions(web: web, workspace: ws, location: FakeLocation(), metric: false) }

    @Test func opensResults() async throws {
        _ = try await actions.run(req("web_search", ["query": .string("Avengers & Doomsday+"), "site": .string("youtube")]))
        #expect(ws.opened.map(\.absoluteString) == ["https://www.youtube.com/results?search_query=Avengers%20%26%20Doomsday%2B"])
        #expect(web.asked.isEmpty)
    }

    @Test func playsTheTopVideo() async throws {
        web.replies["youtube.com/results"] = #"x"videoRenderer":{"videoId":"abcDEF12_-9","t":1}"videoRenderer":{"videoId":"zzzzzzzzzzz""#
        let out = try await actions.run(req("web_search", ["query": .string("dune"), "site": .string("youtube"), "play": .bool(true)]))
        #expect(ws.opened.map(\.absoluteString) == ["https://www.youtube.com/watch?v=abcDEF12_-9"])
        #expect(out.result["opened"]?.string == "video")
    }

    @Test func fallsBackToResultsWhenNoVideoIsFound() async throws {
        let out = try await actions.run(req("web_search", ["query": .string("dune"), "site": .string("youtube"), "play": .bool(true)]))
        #expect(out.result["opened"]?.string == "results")
    }

    @Test(arguments: ["google", "youtube", "maps", "directions", "spotify", "amazon", "wikipedia", "reddit", "github"])
    func aQueryCannotChangeTheAddress(site: String) throws {
        let u = try #require(WebActions.page(site, "a/../b?x=1#y&z=2"))
        #expect(u.fragment() == nil && !u.absoluteString.contains("&z=2") && !u.absoluteString.contains("?x=1"))
    }

    @Test func looksUpFactsAndHeadlines() async throws {
        web.replies["news.google.com"] = "<rss><channel><title>Feed</title><item><title>Chip maker grows - The Paper</title><pubDate>Mon</pubDate><source url=\"u\">The Paper</source></item></channel></rss>"
        web.replies["wikipedia.org"] = #"{"query":{"pages":{"9":{"index":2,"title":"B","extract":"bb"},"7":{"index":1,"title":"A","extract":"aa"}}}}"#
        let r = try await actions.run(req("look_up", ["query": .string("nvidia")])).result
        #expect(r["headlines"] == .array([.object(["title": .string("Chip maker grows"), "date": .string("Mon")])]))
        guard case .array(let f)? = r["facts"] else { Issue.record("no facts"); return }
        #expect(f.map { $0["title"]?.string } == ["A", "B"])
    }

    @Test func topHeadlinesAskNothingElse() async throws {
        web.replies["news.google.com"] = "<rss><channel><item><title>One</title></item></channel></rss>"
        _ = try await actions.run(req("look_up", [:]))
        #expect(web.asked.count == 1 && web.asked[0].path() == "/rss")
    }

    @Test func weatherRoundsTheLocation() async throws {
        web.replies["api.open-meteo.com"] = #"{"current":{"temperature_2m":37.6,"weather_code":0},"daily":{"time":["2026-12-22"],"temperature_2m_max":[47.2],"temperature_2m_min":[32.9],"precipitation_probability_max":[40],"weather_code":[61]}}"#
        let r = try await actions.run(req("weather", [:])).result
        #expect(r["now"]?["temp"] == .number(38) && r["now"]?["sky"]?.string == "clear" && r["place"] == nil)
        let asked = web.asked.map(\.absoluteString).joined()
        #expect(asked.contains("latitude=12.3&") && !asked.contains("12.34"))
    }

    @Test func noNetworkAndNoPlace() async {
        #expect(await message { _ = try await actions.run(req("weather", ["place": .string("Boston")])) } == "no internet")
        web.replies["geocoding"] = "{}"
        #expect(await message { _ = try await actions.run(req("weather", ["place": .string("Xqzt")])) } == "no such place")
    }
}

final class FakeMac: MacSystem {
    var log: [String] = []
    var level: Int? = 50
    func lock() -> Bool { log.append("lock"); return true }
    func sleepDisplay() async throws { log.append("display") }
    func sleepMac() async throws { log.append("sleep") }
    func setDarkMode(_ on: Bool) async throws { log.append("dark \(on)") }
    func screenshot() async throws { log.append("shot") }
    func brightness() -> Int? { level }
    func setBrightness(_ percent: Int) -> Bool { level = percent; return true }
    func status() -> MacStatus { MacStatus(battery: 80, charging: true, pluggedIn: true, diskFreeGB: 12, heat: "normal") }
}

final class FakeShortcuts: ShortcutsApp {
    var ran: [String] = []
    func names() async throws -> [String] { ["Movie Night", "Lights Off", "--help"] }
    func run(_ name: String) async throws -> Bool { ran.append(name); return true }
}

final class FakeNotes: NotesApp {
    var added: [String] = []
    func add(html: String) async throws { added.append(html) }
}

@MainActor @Suite struct MacAndShortcutTests {
    @Test func controls() async throws {
        let m = FakeMac(), a = MacControl(mac: m)
        for x in ["lock_screen", "dark_mode", "light_mode", "screenshot"] { _ = try await a.run(req("mac_control", ["action": .string(x)])) }
        #expect(m.log == ["lock", "dark true", "dark false", "shot"])
        _ = try await a.run(req("mac_control", ["action": .string("brightness"), "delta": .number(-90)]))
        #expect(m.level == 5)  // never black
        m.level = nil
        #expect(await message { _ = try await a.run(req("mac_control", ["action": .string("brightness"), "level": .number(9)])) } == "this screen's brightness can't be changed")
        #expect(try await a.run(req("mac_status", [:])).result["battery"] == .number(80))
    }

    @Test func shortcuts() async throws {
        let s = FakeShortcuts(), a = ShortcutActions(shortcuts: s)
        _ = try await a.run(req("run_shortcut", ["name": .string("movie night")]))
        #expect(s.ran == ["Movie Night"])
        for bad in ["--help", "make coffee", "movie", "lights", "Movie Nigt", ""] {
            #expect(await message { _ = try await a.run(req("run_shortcut", ["name": .string(bad)])) } == "no such shortcut")
        }
    }

    @Test func notesStayText() async throws {
        let n = FakeNotes()
        _ = try await NoteActions(notes: n).run(req("create_note", ["text": .string("a <b> & c\n\nd")]))
        #expect(n.added == ["<div>a &lt;b&gt; &amp; c</div><div><br></div><div>d</div>"])
    }
}
