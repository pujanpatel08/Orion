import Foundation
import AppKit
import Testing
@testable import Orion

struct SystemPausesTests {
    private func makeListener() -> WakeListener {
        let models = VoiceModels(dir: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString),
                                 loader: FluidLoader())
        return WakeListener(mic: FileMic(url: URL(filePath: "/dev/null")), models: models, isSpeaking: { false })
    }

    @Test func sleepAndLockPause() {
        let listener = makeListener()
        let workspace = NotificationCenter(), distributed = NotificationCenter()
        let pauses = SystemPauses(listener: listener, workspace: workspace, distributed: distributed, isBluetooth: { false })
        withExtendedLifetime(pauses) {
            let pairs: [(NotificationCenter, Notification.Name, Notification.Name, WakePause)] = [
                (workspace, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, .asleep),
                (workspace, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, .screenOff),
                (distributed, .init("com.apple.screenIsLocked"), .init("com.apple.screenIsUnlocked"), .locked),
            ]
            for (center, on, off, reason) in pairs {
                #expect(!listener.pauses.contains(reason))
                center.post(name: on, object: nil)
                #expect(listener.pauses.contains(reason))
                center.post(name: off, object: nil)
                #expect(!listener.pauses.contains(reason))
            }
        }
    }

    @Test func bluetoothInputPauses() {
        let listener = makeListener()
        let pauses = SystemPauses(listener: listener, workspace: NotificationCenter(), distributed: NotificationCenter(),
                                  isBluetooth: { true })
        withExtendedLifetime(pauses) { #expect(listener.pauses.contains(.bluetoothInput)) }
    }
}
