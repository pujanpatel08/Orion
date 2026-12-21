import SwiftUI

/// Settings > Voice: which voice Orion speaks with, when it reads replies aloud, and whether the models are ready.
struct VoiceSettingsSection: View {
    let speaker: Speaker
    let models: VoiceModels
    @AppStorage(VoiceChoice.key) private var voiceID = VoiceChoice.fallback
    @AppStorage(SpeakReplies.key) private var speakReplies = SpeakReplies.voiceTurns.rawValue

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
            Text(readinessLine).font(.caption).foregroundStyle(.secondary)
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
