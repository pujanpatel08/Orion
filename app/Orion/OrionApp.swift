import SwiftUI

@main
struct OrionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("Orion", systemImage: "sparkle") {
            MenuContent(controller: delegate.controller) { delegate.popup?.show(chime: false) }
        }
    }
}
