import AppKit
import SwiftUI

/// Settings > Voice: which voice Orion speaks with, when it reads replies aloud, and whether the models are ready.
struct VoiceSettingsSection: View {
    let speaker: Speaker
    let models: VoiceModels
    let wake: WakeListener
    @AppStorage(VoiceChoice.key) private var voiceID = VoiceChoice.fallback
    @AppStorage(SpeakReplies.key) private var speakReplies = SpeakReplies.voiceTurns.rawValue
    @AppStorage(WakeSetting.key) private var listenForWake = false

    var body: some View {
        Section("Voice") {
            Picker("Voice", selection: Binding(get: { VoiceChoice.all.contains { $0.id == voiceID } ? voiceID : VoiceChoice.fallback },
                                               set: { voiceID = $0; speaker.voice = $0 })) {
                ForEach(VoiceChoice.all, id: \.id) { choice in
                    Text(choice.name).tag(choice.id)
                }
            }
            .pickerStyle(.radioGroup)
            HStack {
                ForEach(VoiceChoice.all, id: \.id) { choice in
                    Button { preview(choice.id) } label: { Label(choice.name, systemImage: "play.fill") }
                        .disabled(models.readiness != .ready)
                }
            }
            Picker("Speak replies", selection: $speakReplies) {
                Text("When I talk to Orion").tag(SpeakReplies.voiceTurns.rawValue)
                Text("Always").tag(SpeakReplies.always.rawValue)
                Text("Never").tag(SpeakReplies.never.rawValue)
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Listen for \"Hey Orion\"", isOn: $listenForWake)
                    .onChange(of: listenForWake) { _, on in Task { await wake.setEnabled(on) } }
                Text("Keeps the microphone on (orange dot). Only what follows \"Hey Orion\" is used; everything else is ignored.")
                    .font(.caption).foregroundStyle(.secondary)
                if listenForWake, let line = wakeLine {
                    HStack {
                        Text(line).font(.caption).foregroundStyle(.secondary)
                        if wake.pauses.contains(.micDenied) {
                            Button("Open Settings") { Self.openMicrophoneSettings() }
                        }
                    }
                }
            }
            Text(readinessLine).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var wakeLine: String? {
        if wake.pauses.contains(.micDenied) { return wake.note ?? VoiceController.denied }
        if wake.state == .starting { return "Getting the voice ready…" }
        guard wake.state == .paused else { return nil }
        // A pause with no reason carries a note (a failed load, or the mic ending the stream).
        if let reason = wake.pauses.sorted(by: { $0.rawValue < $1.rawValue }).first {
            return "Paused: \(Self.label(reason))"
        }
        return wake.note ?? "Paused"
    }

    private static func label(_ r: WakePause) -> String {
        switch r {
        case .pushToTalk: "push to talk"
        case .asleep: "Mac asleep"
        case .screenOff: "screen off"
        case .locked: "screen locked"
        case .bluetoothInput: "Bluetooth headset"
        case .micDenied: "microphone not allowed"
        }
    }

    private static func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    private var readinessLine: String {
        switch models.readiness {
        case .ready: "Voice ready"
        case .loading(let p): "Getting the voice ready… \(Int((p * 100).rounded()))%"
        case .notLoaded: "Getting the voice ready…"
        case .failed(let message): message
        }
    }

    /// Speaks the sample in `id` without changing the chosen voice (the speaker reads its voice when a sentence is queued).
    private func preview(_ id: String) {
        let chosen = speaker.voice
        speaker.stop()
        speaker.voice = id
        speaker.enqueue("Hi, I'm Orion. This is how I sound.")
        speaker.voice = chosen
    }
}
