import SwiftUI

struct MenuContent: View {
    let controller: AppController
    let askOrion: () -> Void

    var body: some View {
        Text(controller.statusLine)
        ForEach(controller.warnings, id: \.self) { Text($0) }
        Divider()
        Button("Ask Orion…", action: askOrion)
        Divider()
        Button("Quit Orion") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }
}
