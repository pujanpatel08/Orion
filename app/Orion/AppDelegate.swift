import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = AppController()
    private(set) var popup: PopupPresenter?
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

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if AppEnvironment.isRunningTests { return .terminateNow }
        Task { @MainActor in
            await controller.shutdown()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
