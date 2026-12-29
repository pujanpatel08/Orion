import SwiftUI

/// Settings > ElevenLabs: the key, the voice and the switch.
struct CloudVoiceSection: View {
    let speaker: Speaker
    @Bindable var cloud: CloudVoice
    @State private var key = ""

    var body: some View {
        Section("ElevenLabs voice") {
            if cloud.hasKey {
                Toggle("Speak with ElevenLabs", isOn: $cloud.isOn)
                Picker("ElevenLabs voice", selection: $cloud.voice) {
                    if let v = cloud.voice, !cloud.voices.contains(v) { Text(v.name ?? "Chosen voice").tag(Optional(v)) }
                    ForEach(cloud.voices) { Text($0.name ?? $0.voiceId).tag(Optional($0)) }
                }
                HStack {
                    Button("Try it") {
                        speaker.stop()
                        speaker.enqueue("Hi, I'm Orion. This is how I sound.", cloudOK: true)
                    }
                    .disabled(!cloud.isOn || cloud.voice == nil)
                    Button("Remove key", role: .destructive) { cloud.removeKey() }
                }
            } else {
                SecureField("API key", text: $key)
                Button(cloud.isConnecting ? "Connecting…" : "Connect") {
                    let typed = key
                    key = ""
                    Task { await cloud.connect(key: typed) }
                }
                .disabled(key.isEmpty || cloud.isConnecting)
            }
            if let note = cloud.note { Text(note).font(.caption).foregroundStyle(.secondary) }
            Text("Sends the text of a reply to ElevenLabs and uses your credits. Replies that touch your email, calendar, messages, screen, files or saved facts keep the Mac voice, as do replies when ElevenLabs is slow or offline.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task(id: cloud.hasKey) { await cloud.loadVoices() }
    }
}
