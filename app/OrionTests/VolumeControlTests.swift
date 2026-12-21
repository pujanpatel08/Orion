import Testing
import Foundation
@testable import Orion

final class FakeAudio: SystemVolume {
    var level = 50
    var muted = false
    func volume() -> Int { level }
    func setVolume(_ p: Int) { level = p }
    func isMuted() -> Bool { muted }
    func setMuted(_ m: Bool) { muted = m }
}

@MainActor @Suite struct VolumeControlTests {
    func req(_ args: [String: JSONValue]) -> ActionRequest {
        ActionRequest(callId: "c", requestId: "r", tool: "set_volume", args: .object(args), tier: .auto, reason: "named", summary: "x", tainted: false)
    }

    @Test func volumeSetAndUndoRestores() async throws {
        let a = FakeAudio()
        let v = VolumeControl(audio: a)
        let out = try await v.run(req(["level": .number(20)]))
        #expect(a.level == 20 && out.result["level"] == .number(20))
        let undo = try #require(out.undo)
        a.level = 77
        try await v.invert(undo)
        #expect(a.level == 50 && a.muted == false)
    }

    @Test func deltaClamps() async throws {
        let a = FakeAudio(); a.level = 95
        _ = try await VolumeControl(audio: a).run(req(["delta": .number(30)]))
        #expect(a.level == 100)
        _ = try await VolumeControl(audio: a).run(req(["delta": .number(-300)]))
        #expect(a.level == 0)
    }

    @Test func muteToggle() async throws {
        let a = FakeAudio()
        let v = VolumeControl(audio: a)
        let m = try await v.run(req(["mute": .bool(true)]))
        #expect(a.muted && a.level == 50 && m.result["muted"] == .bool(true))
        _ = try await v.run(req(["mute": .bool(false)]))
        #expect(!a.muted)
        try await v.invert(try #require(m.undo))
        #expect(!a.muted)
    }

    @Test func settingALevelUnmutes() async throws {
        let a = FakeAudio(); a.muted = true
        let out = try await VolumeControl(audio: a).run(req(["level": .number(30)]))
        #expect(!a.muted)
        try await VolumeControl(audio: a).invert(try #require(out.undo))
        #expect(a.muted && a.level == 50)
    }
}
