import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MenuContent: View {
    let controller: AppController
    let askOrion: () -> Void
    let openChat: () -> Void
    let windows: () -> MemoryWindows?
    let openSettings: () -> Void
    @AppStorage(HeadsUp.offKey) private var headsUpOff = false
    @AppStorage(Hands.pausedKey) private var actionsPaused = false

    var body: some View {
        Text(controller.statusLine)
        ForEach(controller.warnings, id: \.self) { Text($0) }
        Divider()
        Button("Ask Orion…", action: askOrion)
        Button("Open Chat", action: openChat)
        Divider()
        Menu("Import memories") {
            Button("Claude memory export…") { pick([.zip, markdown], kind: .claudeExport) }
            Button("About-me doc…") { pick([markdown, .plainText], kind: .aboutMe) }
            Button("Paste a memory dump…") { windows()?.showPaste() }
        }
        if let p = controller.importer.progress {
            Text("Importing… \(p.done)/\(p.total)")
        }
        if let e = controller.importer.lastError {
            Text(e)
        }
        Button("Review pending memories (\(controller.review.rows.count))…") { windows()?.showReview() }
        Divider()
        Toggle("Pause actions", isOn: $actionsPaused)
        Toggle("Calendar heads-ups", isOn: $headsUpOff.inverted)
        Button("Settings…", action: openSettings)
            .keyboardShortcut(",")
        Button("Quit Orion") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var markdown: UTType { UTType(filenameExtension: "md") ?? .plainText }

    private func pick(_ types: [UTType], kind: ImportKind) {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let importer = controller.importer
        Task { @MainActor in
            do {
                _ = try await importer.start(file: url, kind: kind)
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn't import that file."
                alert.informativeText = (error as? ImportStageError)?.errorDescription
                    ?? "Is Orion's brain running? Details are in brain.log in the Orion logs folder."
                alert.runModal()
            }
        }
    }
}

nonisolated extension Bool {
    /// `$flag.inverted` for a switch that shows the opposite of a stored value. SwiftUI may read a menu's
    /// switches off the main thread, where a `Binding(get:set:)` written in a view crashes the app.
    var inverted: Bool {
        get { !self }
        set { self = !newValue }
    }
}
