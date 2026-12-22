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
        s.nowPlaying = [.spotify: "paused\nOld Song\nSomeone", .music: "playing\nMade Up Track\nNobody"]
        _ = try await MediaControl(scripter: s).run(req("pause"))
        #expect(s.log.last == "pause music")
    }

    @Test func mediaFallsBackToTheRunningApp() async throws {
        let s = FakeMediaScripter()
        s.running = [.music]
        s.nowPlaying = [.music: "paused\nA\nB"]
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
        // Empty, so it doesn't taint the session and the brain says "Nothing's playing."
        #expect(out.result == .object([:]))
    }

    // The brain's "what's playing" reply reads `track` and `artist` (agent._fast_reply).
    @Test func nowPlayingReturnsTrackAndArtist() async throws {
        let s = FakeMediaScripter()
        s.running = [.spotify]
        s.nowPlaying = [.spotify: "playing\nMade Up - Track\nNobody"]
        let out = try await MediaControl(scripter: s).run(req("now_playing"))
        #expect(out.result["track"]?.string == "Made Up - Track")
        #expect(out.result["artist"]?.string == "Nobody")
        #expect(out.result["state"]?.string == "playing")
        #expect(out.result["app"]?.string == "Spotify")
    }

    @Test func aStoppedPlayerHasNoTrack() async throws {
        let s = FakeMediaScripter()
        s.running = [.music]
        s.nowPlaying = [.music: "stopped"]
        let out = try await MediaControl(scripter: s).run(req("now_playing"))
        #expect(out.result == .object([:]))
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
