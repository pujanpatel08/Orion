import AudioToolbox
import CoreAudio
import Foundation

/// set_volume: a level, a change by a delta, or mute and unmute. Undo puts back the old level and mute.
final class VolumeControl: ActionRunner {
    let tools: Set<String> = ["set_volume"]
    let undoKinds: Set<UndoRecord.Kind> = [.restoreVolume]

    private let audio: any SystemVolume

    init(audio: any SystemVolume) { self.audio = audio }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        let prevLevel = audio.volume(), prevMuted = audio.isMuted()
        if case .number(let n)? = req.args["level"] {
            audio.setVolume(Self.clamp(Int(n)))
            audio.setMuted(false)
        } else if case .number(let d)? = req.args["delta"] {
            audio.setVolume(Self.clamp(prevLevel + Int(d)))
            audio.setMuted(false)
        } else if case .bool(let m)? = req.args["mute"] {
            audio.setMuted(m)
        } else {
            throw ActionFailure(message: "failed")
        }
        let result: JSONValue = .object(["level": .number(Double(audio.volume())), "muted": .bool(audio.isMuted())])
        let undo = UndoRecord(id: UUID().uuidString, summary: "Volume back to \(prevLevel)%\(prevMuted ? " (muted)" : "")",
                              kind: .restoreVolume,
                              payload: .object(["level": .number(Double(prevLevel)), "muted": .bool(prevMuted)]))
        return RunOutcome(result: result, undo: undo)
    }

    func invert(_ record: UndoRecord) async throws {
        guard record.kind == .restoreVolume, case .number(let l)? = record.payload["level"], case .bool(let m)? = record.payload["muted"] else {
            throw ActionFailure(message: "failed")
        }
        audio.setVolume(Self.clamp(Int(l)))
        audio.setMuted(m)
    }

    static func clamp(_ v: Int) -> Int { min(100, max(0, v)) }
}

/// The default output device's volume and mute through CoreAudio. A device with no mute control
/// counts as muted at volume 0.
final class CoreAudioOutput: SystemVolume {
    private func device() -> AudioObjectID {
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    private func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }

    func volume() -> Int {
        var a = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        var v = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device(), &a, 0, nil, &size, &v) == noErr else { return 0 }
        return Int((v * 100).rounded())
    }

    func setVolume(_ percent: Int) {
        var a = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        var v = Float32(VolumeControl.clamp(percent)) / 100
        AudioObjectSetPropertyData(device(), &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
    }

    func isMuted() -> Bool {
        var a = address(kAudioDevicePropertyMute)
        guard AudioObjectHasProperty(device(), &a) else { return volume() == 0 }
        var m = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device(), &a, 0, nil, &size, &m) == noErr else { return false }
        return m != 0
    }

    func setMuted(_ muted: Bool) {
        var a = address(kAudioDevicePropertyMute)
        guard AudioObjectHasProperty(device(), &a) else { return }
        var m = UInt32(muted ? 1 : 0)
        AudioObjectSetPropertyData(device(), &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m)
    }
}
