import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = AppController()
    private(set) var popup: PopupPresenter?
    private(set) var chatWindow: ChatWindow?
    private(set) var memoryWindows: MemoryWindows?
    let settingsWindow = SettingsWindow()
    let voiceModels = VoiceModels(dir: OrionPaths.current.voiceDir, loader: FluidLoader())
    #if DEBUG
    private var debugProbe: DebugProbe?
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        if AppEnvironment.isRunningTests { return }
        TerminationSignals.install { NSApp.terminate(nil) }
        // Opening Orion's menu bar menu is the "activate" moment until the hotkey popup lands.
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { _ = ActivationSound.shared.play() }
        }
        setUpPopup()
        setUpImports()
        DockPresence.shared.start()
        Task { @MainActor in await controller.launch() }
    }

    private func setUpPopup() {
        let store = ChatStore()
        let chat = ChatController(brain: controller.client, store: store)
        controller.chatHandler = { chat.handle($0) }
        controller.connectionLostHandlers.append { store.connectionLost(at: .now) }
        let window = ChatWindow(store: store, chat: chat)
        chatWindow = window
        popup = PopupPresenter(store: store, controller: chat, status: { [controller] in controller.statusLine },
                               openWindow: { window.show() })
        #if DEBUG
        if let popup { debugProbe = DebugProbe(popup: popup, store: store, chat: chat, chatWindow: window) { [controller] in controller.statusLine } }
        debugProbe?.attachVoice(voiceModels)
        #endif
    }

    private func setUpImports() {
        let importer = controller.importer, review = controller.review, client = controller.client
        let windows = MemoryWindows(importer: importer, review: review, brain: client)
        memoryWindows = windows
        controller.importHandler = { importer.handle($0) }
        controller.connectionLostHandlers.append { importer.connectionLost() }
        controller.onConnected = { [voiceModels] in
            Task { @MainActor in try? await review.refresh(using: client) }
            // Warm the voice models after the brain is up so the first typed reply is not delayed.
            Task(priority: .utility) { @MainActor in await voiceModels.warm() }
        }
        importer.onDone = { pending in
            Task { @MainActor in
                try? await review.refresh(using: client)
                if pending > 0 { windows.showReview() }
            }
        }
        #if DEBUG
        debugProbe?.attachMemory(importer: importer, review: review, windows: windows, brain: client)
        debugProbe?.attachSettings(settingsWindow)
        #endif
    }

    /// Clicking Orion's pinned Dock icon while it runs: bring up a window, or the popup if none is open.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { if let chatWindow { chatWindow.show() } else { popup?.show() } }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if AppEnvironment.isRunningTests { return .terminateNow }
        Task { @MainActor in
            await controller.shutdown()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
