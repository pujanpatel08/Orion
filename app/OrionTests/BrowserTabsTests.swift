import Foundation
import Testing
@testable import Orion

@MainActor @Suite struct BrowserTabsTests {
    private func tab(_ id: String, _ url: String, _ title: String = "", win: String = "1", active: Bool = false) -> BrowserTab {
        BrowserTab(windowID: win, id: id, url: url, title: title, isActive: active)
    }
    private func req(_ site: String) -> ActionRequest {
        ActionRequest(callId: "c", requestId: "r", tool: "close_tab", args: .object(["site": .string(site)]),
                      tier: .auto, reason: "named", summary: "x", tainted: false)
    }
    private func run(_ site: String, _ f: FakeBrowserScripter) async -> (RunOutcome?, String?) {
        do { return (try await BrowserTabs(scripter: f).run(req(site)), nil) }
        catch { return (nil, (error as? ActionFailure)?.message ?? "\(error)") }
    }

    @Test func closesTheNewestTabOfThatSiteOnly() async {
        let f = FakeBrowserScripter()
        f.open = [(.chrome, [tab("1", "https://www.youtube.com/watch"), tab("2", "https://www.youtube.com/"),
                             tab("3", "https://example.com/", "How YouTube works", active: true)])]
        let (out, _) = await run("YouTube", f)
        #expect(f.closed == ["chrome 2"])
        #expect(out?.result == .object(["done": .bool(true)]))  // no page text comes back
    }

    @Test func theTabInViewWins() async {
        let f = FakeBrowserScripter()
        f.open = [(.chrome, [tab("1", "https://www.youtube.com/", active: true), tab("2", "https://www.youtube.com/")])]
        _ = await run("youtube", f)
        #expect(f.closed == ["chrome 1"])
    }

    @Test func fallsBackToTheTitleThenTheNextBrowser() async {
        let f = FakeBrowserScripter()
        f.open = [(.chrome, [tab("1", "https://example.com/")]),
                  (.safari, [tab("4", "https://mail.google.com/", "Inbox - Gmail")])]
        _ = await run("Gmail", f)
        #expect(f.closed == ["safari 4"])
    }

    @Test func noNameClosesTheTabInFront() async {
        let f = FakeBrowserScripter()
        f.open = [(.chrome, [tab("1", "https://a.com/"), tab("2", "https://b.com/", active: true), tab("9", "https://c.com/", win: "2", active: true)])]
        _ = await run("", f)
        #expect(f.closed == ["chrome 2"])
    }

    @Test func aNamedBrowserIsTheOnlyOneTouched() async throws {
        let f = FakeBrowserScripter()
        f.open = [(.safari, [tab("1", "https://a.com/", active: true)]), (.chrome, [tab("2", "https://b.com/", active: true)])]
        let r = ActionRequest(callId: "c", requestId: "r", tool: "close_tab", args: .object(["browser": .string("chrome")]),
                              tier: .auto, reason: "named", summary: "x", tainted: false)
        _ = try await BrowserTabs(scripter: f).run(r)
        #expect(f.closed == ["chrome 2"])
    }

    @Test func nothingMatchingClosesNothing() async {
        let f = FakeBrowserScripter()
        #expect(await run("youtube", f).1 == "no browser is open")
        f.open = [(.chrome, [tab("1", "https://notyoutube.com/", "youtubers", active: true)])]
        #expect(await run("youtube", f).1 == "no such tab")
        f.error = BrowserScriptError.notAuthorised(.chrome)
        #expect(await run("youtube", f).1 == "Orion isn't allowed to control Google Chrome. Allow it in Privacy & Security → Automation.")
        #expect(f.closed.isEmpty)
    }

    @Test func hostsMatchByWholeLabel() {
        #expect(BrowserTabs.hostMatches("https://gist.github.com/x", "github"))
        #expect(BrowserTabs.hostMatches("https://github.com/x", "github.com"))
        #expect(!BrowserTabs.hostMatches("https://evilgithub.com/", "github.com"))
        #expect(!BrowserTabs.hostMatches("https://a.com/youtube", "youtube"))
        #expect(!BrowserTabs.hostMatches("https://a.com/", "com"))
    }

    @Test func onlyDigitsGetIntoAScript() {
        #expect(BrowserScripter.closeSource(tab("12", "", win: "34"), in: .chrome)?.contains("whose id is \"12\"") == true)
        for bad in ["", "1\" & (do shell script \"x\")", "1 2", "١"] {
            #expect(BrowserScripter.closeSource(tab(bad, ""), in: .chrome) == nil)
            #expect(BrowserScripter.closeSource(tab("1", "", win: bad), in: .safari) == nil)
        }
    }

    @Test func listScriptsCannotDoAnythingElse() {
        for s in [BrowserScripter.chromeList, BrowserScripter.safariList] {
            for word in ["do shell script", "JavaScript", "System Events", "execute", "delete"] { #expect(!s.contains(word)) }
        }
    }
}
