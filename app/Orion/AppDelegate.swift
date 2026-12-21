import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = AppController()
    private(set) var popup: PopupPresenter?
    private(set) var memoryWindows: MemoryWindows?
    let settingsWindow = SettingsWindow()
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
        let model = PopupModel()
        let chat = ChatController(brain: controller.client, model: model)
        controller.chatHandler = { chat.handle($0) }
        controller.connectionLostHandlers.append { model.connectionLost(at: .now) }
        popup = PopupPresenter(model: model, controller: chat) { [controller] in controller.statusLine }
        #if DEBUG
        if let popup { debugProbe = DebugProbe(popup: popup, model: model, chat: chat) { [controller] in controller.statusLine } }
        #endif
    }

    private func setUpImports() {
        let importer = controller.importer, review = controller.review, client = controller.client
        let windows = MemoryWindows(importer: importer, review: review, brain: client)
        memoryWindows = windows
        controller.importHandler = { importer.handle($0) }
        controller.connectionLostHandlers.append { importer.connectionLost() }
        controller.onConnected = { Task { @MainActor in try? await review.refresh(using: client) } }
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
        if !flag { popup?.show() }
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
