import AppKit
import Foundation

/// Pauses wake listening while the Mac sleeps, the screen is off or locked, or the input is a Bluetooth headset.
final class SystemPauses {
    private let listener: WakeListener
    private let isBluetooth: () -> Bool
    private nonisolated(unsafe) var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var routeToken: AnyObject?

    init(listener: WakeListener,
         workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
         distributed: NotificationCenter = DistributedNotificationCenter.default(),
         isBluetooth: @escaping () -> Bool = MicRoute.defaultInputIsBluetooth) {
        self.listener = listener
        self.isBluetooth = isBluetooth
        pair(workspace, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, .asleep)
        pair(workspace, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, .screenOff)
        pair(distributed, .init("com.apple.screenIsLocked"), .init("com.apple.screenIsUnlocked"), .locked)
        updateBluetooth()
        routeToken = MicRoute.onDefaultInputChange { [weak self] in
            Task { @MainActor in self?.updateBluetooth() }
        }
    }

    deinit {
        for (center, o) in observers { center.removeObserver(o) }
    }

    private func updateBluetooth() {
        if isBluetooth() { listener.pause(.bluetoothInput) } else { listener.resume(.bluetoothInput) }
    }

    private func pair(_ center: NotificationCenter, _ on: Notification.Name, _ off: Notification.Name, _ reason: WakePause) {
        observers.append((center, center.addObserver(forName: on, object: nil, queue: .main) { [weak listener] _ in
            MainActor.assumeIsolated { listener?.pause(reason) }
        }))
        observers.append((center, center.addObserver(forName: off, object: nil, queue: .main) { [weak listener] _ in
            MainActor.assumeIsolated { listener?.resume(reason) }
        }))
    }
}
