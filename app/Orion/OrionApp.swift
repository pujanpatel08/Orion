import SwiftUI

@main
struct OrionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("Orion", image: "MenuBarOrion") {
            MenuContent(controller: delegate.controller,
                        askOrion: { delegate.popup?.show(chime: false) },
                        windows: { delegate.memoryWindows },
                        openSettings: { delegate.settingsWindow.show() })
        }
    }
}
