import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = AppController()
    private(set) var popup: PopupPresenter?
    private(set) var chatWindow: ChatWindow?
    private(set) var memoryWindows: MemoryWindows?
    let settingsWindow = SettingsWindow()
    let voiceModels = VoiceModels(dir: OrionPaths.current.voiceDir, loader: FluidLoader())
    private var wake: WakeListener?
    private var systemPauses: SystemPauses?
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
        let latency = VoiceLatency()
        let player = AudioPlayer()
        player.onPlayStart = { [latency] in latency.firstAudio(at: .now) }
        let speaker = Speaker(tts: DeferredTTS(models: voiceModels), output: player, voice: VoiceChoice.current())
        var mic: any StreamingAudioInput = MicCapture()
        #if DEBUG
        if let wav = ProcessInfo.processInfo.environment["ORION_FAKE_MIC_WAV"] { mic = FileMic(url: URL(filePath: wav)) }
        #endif
        let wake = WakeListener(mic: mic, models: voiceModels, isSpeaking: { speaker.isSpeaking })
        self.wake = wake
        systemPauses = SystemPauses(listener: wake)
        settingsWindow.configureVoice(speaker: speaker, models: voiceModels, wake: wake)
        let chat = ChatController(brain: controller.client, store: store, speaker: speaker,
                                  speakSetting: { SpeakReplies.current() })
        let voice = VoiceController(mic: mic, models: voiceModels, speaker: speaker, store: store, chat: chat,
                                   latency: latency, wake: wake, showPopup: { [weak self] in
                                       // A wake opens the popup with the chime; the listener ignores the chime itself.
                                       self?.popup?.showForWake()
                                       wake.deafen(for: WakeTuning.chimeDeafen)
                                   })
        wake.onWake = { await voice.handleWake($0, endedAt: $1) }
        controller.chatHandler = { chat.handle($0) }
        controller.connectionLostHandlers.append { store.connectionLost(at: .now) }
        let window = ChatWindow(store: store, chat: chat, voice: voice)
        chatWindow = window
        popup = PopupPresenter(store: store, controller: chat, status: { [controller] in controller.statusLine },
                               voice: voice, openWindow: { window.show() })
        #if DEBUG
        if let popup { debugProbe = DebugProbe(popup: popup, store: store, chat: chat, chatWindow: window) { [controller] in controller.statusLine } }
        debugProbe?.attachVoice(voiceModels, controller: voice, speaker: speaker, latency: latency, wake: wake, mic: mic)
        #endif
    }

    private func setUpImports() {
        let importer = controller.importer, review = controller.review, client = controller.client
        let windows = MemoryWindows(importer: importer, review: review, brain: client)
        memoryWindows = windows
        controller.importHandler = { importer.handle($0) }
        controller.connectionLostHandlers.append { importer.connectionLost() }
        controller.onConnected = { [voiceModels, weak self] in
            Task { @MainActor in try? await review.refresh(using: client) }
            // Warm the voice models after the brain is up so the first typed reply is not delayed.
            Task(priority: .utility) { @MainActor in
                await voiceModels.warm()
                if WakeSetting.isOn() { await self?.wake?.setEnabled(true) }
            }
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
