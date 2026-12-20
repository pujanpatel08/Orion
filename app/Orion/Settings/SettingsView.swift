import KeyboardShortcuts
import SwiftUI

/// Orion's settings: the popup hotkey and opening at login.
struct SettingsView: View {
    private let canRegister = LoginItem.canRegister(bundleURL: Bundle.main.bundleURL)
    @State private var openAtLogin = LoginItem.isEnabled
    @State private var error: String?

    var body: some View {
        Form {
            KeyboardShortcuts.Recorder("Popup hotkey:", name: .togglePopup)
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Open at login", isOn: Binding(get: { openAtLogin }, set: { set($0) }))
                    .disabled(!canRegister)
                if !canRegister {
                    Text("Install to /Applications to enable.").font(.caption).foregroundStyle(.secondary)
                } else if LoginItem.needsApproval {
                    Text("Allow Orion in System Settings > General > Login Items.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { openAtLogin = LoginItem.isEnabled }
    }

    private func set(_ on: Bool) {
        do {
            try LoginItem.setEnabled(on)
            error = nil
        } catch {
            self.error = (error as? LoginItemError)?.errorDescription ?? "Couldn't change the login item."
        }
        openAtLogin = LoginItem.isEnabled
    }
}
