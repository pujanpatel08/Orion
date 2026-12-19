import SwiftUI

@main
struct OrionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("Orion", systemImage: "sparkle") {
            Button("Quit Orion") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
    }
}
