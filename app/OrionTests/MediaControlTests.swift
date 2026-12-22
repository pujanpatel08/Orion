import Testing
import Foundation
@testable import Orion

@MainActor @Suite struct MediaControlTests {
    func req(_ action: String) -> ActionRequest {
        ActionRequest(callId: "c", requestId: "r", tool: "media", args: .object(["action": .string(action)]),
                      tier: .auto, reason: "named", summary: "x", tainted: false)
    }

    @Test func mediaPicksPlayingApp() async throws {
        let s = FakeMediaScripter()
        s.running = [.spotify, .music]
        s.nowPlaying = [.spotify: "paused|Old Song - Someone", .music: "playing|Made Up Track - Nobody"]
        _ = try await MediaControl(scripter: s).run(req("pause"))
        #expect(s.log.last == "pause music")
    }

    @Test func mediaFallsBackToTheRunningApp() async throws {
        let s = FakeMediaScripter()
        s.running = [.music]
        s.nowPlaying = [.music: "paused|A - B"]
        _ = try await MediaControl(scripter: s).run(req("play"))
        #expect(s.log.last == "play music")
    }

    @Test func mediaDefaultsToSpotify() async throws {
        let s = FakeMediaScripter()
        _ = try await MediaControl(scripter: s).run(req("pause"))
        #expect(s.log == ["pause spotify"])
    }

    @Test func askingWhatIsPlayingNeverLaunchesAnApp() async throws {
        let s = FakeMediaScripter()
        let out = try await MediaControl(scripter: s).run(req("now_playing"))
        #expect(s.log.isEmpty)
        #expect(out.result["now_playing"]?.string == "nothing is playing")
    }

    @Test func nowPlayingReturnsTheTrack() async throws {
        let s = FakeMediaScripter()
        s.running = [.spotify]
        s.nowPlaying = [.spotify: "playing|Made Up Track - Nobody"]
        let out = try await MediaControl(scripter: s).run(req("now_playing"))
        #expect(out.result["now_playing"]?.string == "Made Up Track - Nobody")
        #expect(out.result["app"]?.string == "Spotify")
    }

    @Test func notAuthorisedMessage() async {
        let s = FakeMediaScripter()
        s.error = MediaScriptError.notAuthorised(.spotify)
        do {
            _ = try await MediaControl(scripter: s).run(req("pause"))
            Issue.record("should have thrown")
        } catch let f as ActionFailure {
            #expect(f.message == "Orion isn't allowed to control Spotify. Allow it in Privacy & Security → Automation.")
        } catch { Issue.record("wrong error \(error)") }
    }

    @Test func templatesAreFixed() {
        #expect(MediaScripter.sources.count == 10)
        for src in MediaScripter.sources {
            #expect(!src.contains("%@"))
            #expect(!src.contains("\\("))
            #expect(src.contains("tell application"))
        }
        #expect(Set(MediaScripter.sources).count == 10)
    }

    @Test func notAuthorisedErrorNumberMapsToTheMessage() {
        #expect(MediaScripter.map(errorNumber: -1743, app: .music) == .notAuthorised(.music))
        #expect(MediaScripter.map(errorNumber: -600, app: .music) == .unavailable(.music))
        #expect(MediaScripter.map(errorNumber: 5, app: .music) == .failed)
    }
}
