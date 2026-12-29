import AppKit
import KeyboardShortcuts
import ServiceManagement
import SwiftUI

/// Orion's settings: the popup hotkey, opening at login and voice.
struct SettingsView: View {
    var voice: (speaker: Speaker, models: VoiceModels, wake: WakeListener, cloud: CloudVoice)?
    private let canRegister = LoginItem.canRegister(bundleURL: Bundle.main.bundleURL)
    // The window is reused, so onAppear runs once: re-read macOS's state whenever Orion or this
    // window comes forward (the owner may have approved or removed Orion in System Settings).
    @State private var status = LoginItem.status
    @State private var error: String?

    var body: some View {
        Form {
            KeyboardShortcuts.Recorder("Popup hotkey:", name: .togglePopup)
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Open at login", isOn: Binding(get: { status == .enabled }, set: { set($0) }))
                    .disabled(!canRegister)
                if !canRegister {
                    Text("Install to /Applications to enable.").font(.caption).foregroundStyle(.secondary)
                } else if status == .requiresApproval {
                    Text("Allow Orion in System Settings > General > Login Items.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
            if let voice { VoiceSettingsSection(speaker: voice.speaker, models: voice.models, wake: voice.wake) }
            if let voice { CloudVoiceSection(speaker: voice.speaker, cloud: voice.cloud) }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in refresh() }
    }

    private func refresh() { status = LoginItem.status }

    private func set(_ on: Bool) {
        do {
            try LoginItem.setEnabled(on)
            error = nil
        } catch {
            self.error = (error as? LoginItemError)?.errorDescription ?? "Couldn't change the login item."
        }
        refresh()
    }
}
