import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = AppController()
    private(set) var popup: PopupPresenter?
    private(set) var chatWindow: ChatWindow?
    private(set) var memoryWindows: MemoryWindows?
    let settingsWindow = SettingsWindow()
    let voiceModels = VoiceModels(dir: OrionPaths.current.voiceDir, loader: FluidLoader())
    private var wake: WakeListener?
    private(set) var hands: Hands?
    private var headsUp: HeadsUp?
    private var confirmation: ConfirmationCenter?
    private var chatStore: ChatStore?
    private var speaker: Speaker?
    private var chatController: ChatController?
    private var voiceController: VoiceController?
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
        setUpHands()
        setUpImports()
        DockPresence.shared.start()
        Task { @MainActor in await controller.launch() }
    }

    private func setUpPopup() {
        let store = ChatStore()
        chatStore = store
        let latency = VoiceLatency()
        let player = AudioPlayer()
        player.onPlayStart = { [latency] in latency.firstAudio(at: .now) }
        let speaker = Speaker(tts: DeferredTTS(models: voiceModels), output: player, voice: VoiceChoice.current())
        var mic: any StreamingAudioInput = MicCapture()
        #if DEBUG
        if let wav = ProcessInfo.processInfo.environment["ORION_FAKE_MIC_WAV"] { mic = FileMic(url: URL(filePath: wav)) }
        #endif
        self.speaker = speaker
        let cloudVoice = CloudVoice()
        speaker.cloud = cloudVoice
        let wake = WakeListener(mic: mic, models: voiceModels, isSpeaking: { speaker.isSpeaking })
        self.wake = wake
        systemPauses = SystemPauses(listener: wake)
        settingsWindow.configureVoice(speaker: speaker, models: voiceModels, wake: wake, cloud: cloudVoice)
        let confirm = ConfirmationCenter(speak: { speaker.enqueue($0) })
        confirmation = confirm
        let chat = ChatController(brain: controller.client, store: store, speaker: speaker,
                                  speakSetting: { SpeakReplies.current() }, confirm: confirm)
        let voice = VoiceController(mic: mic, models: voiceModels, speaker: speaker, store: store, chat: chat,
                                   latency: latency, wake: wake, showPopup: { [weak self] in
                                       self?.popup?.showForWake()
                                   }, confirm: confirm)
        chatController = chat
        voiceController = voice
        speaker.onFinished = { voice.replySpoken() }
        wake.onWake = { await voice.handleWake($0, endedAt: $1) }
        controller.chatHandler = { chat.handle($0) }
        controller.connectionLostHandlers.append { store.connectionLost(at: .now); confirm.cancelAll() }
        let window = ChatWindow(store: store, chat: chat, voice: voice, onWanted: { [controller] in controller.wakeModel() })
        chatWindow = window
        popup = PopupPresenter(store: store, controller: chat, status: { [controller] in controller.statusLine },
                               voice: voice, openWindow: { window.show() }, onAppear: { confirm.panelAppeared() },
                               onWanted: { [controller] in controller.wakeModel() })
        #if DEBUG
        if let popup { debugProbe = DebugProbe(popup: popup, store: store, chat: chat, chatWindow: window) { [controller] in controller.statusLine } }
        debugProbe?.attachVoice(voiceModels, controller: voice, speaker: speaker, latency: latency, wake: wake, mic: mic)
        #endif
    }

    /// The executor for the brain's action requests. Runners are added by the action groups.
    private func setUpHands() {
        guard let store = chatStore else { return }
        let client = controller.client
        let paths = OrionPaths.current
        try? paths.ensureDirectories()
        let confirm = confirmation ?? ConfirmationCenter()
        let undo = UndoJournal(file: paths.auditDir.appending(path: "undo.json"), limit: 20)
        guard let audit = try? AuditLog(dir: paths.auditDir, head: KeychainChainHead()) else {
            controller.actionHandler = { n in
                guard case .actionRun(let r) = n else { return }
                Task { _ = try? await client.call("action.result", ActionResultParams(callId: r.callId, ok: false, error: Executor.noLog), as: OkResult.self) }
            }
            return
        }
        let timers = Timers()
        // The chime, the line in the popup, and the spoken line.
        let tell = { [weak self] (line: String, aloud: Bool) in
            if self?.popup?.isVisible == true { _ = ActivationSound.shared.play() } else { self?.popup?.showForTimer() }
            confirm.announce(line)
            if aloud { self?.speaker?.enqueue(line) }
        }
        timers.onDone = { tell($0, true) }
        var fakeEvents: FakeEventStore?
        var fakeMedia: FakeMediaScripter?
        let eventStore: any EventStoring
        let scripter: any MediaScripting
        let browser: any BrowserScripting
        #if DEBUG
        if ProcessInfo.processInfo.environment["ORION_REAL_HANDS"] == "1" {
            eventStore = EventKitStore(); scripter = MediaScripter(); browser = BrowserScripter()
        } else {
            let fe = FakeEventStore.seeded(), fm = FakeMediaScripter()
            fakeEvents = fe; fakeMedia = fm
            eventStore = fe; scripter = fm; browser = FakeBrowserScripter()
        }
        #else
        eventStore = EventKitStore(); scripter = MediaScripter(); browser = BrowserScripter()
        #endif
        let busy = { [weak store] in confirm.pending != nil || store?.activeRequestId != nil }
        let repeating = Repeating(file: paths.dataDir.appending(path: "repeating.json"), isBusy: busy) { tell($0.line, $0.aloud) }
        repeating.start()
        let saved = SavedCommands(
            file: paths.dataDir.appending(path: "saved.json"),
            isBusy: { [weak self] in
                guard let self else { return true }
                return busy() || !controller.client.isConnected || speaker?.isSpeaking == true || voiceController?.isCapturing == true
            },
            tell: { tell($0, false) },
            run: { [weak self] command in
                guard let self, let chat = chatController else { return }
                controller.wakeModel()
                popup?.showForTimer()
                Task { await chat.runScheduled(command) }
            })
        saved.start()
        chatController?.routine = { [weak saved] in saved?.command(for: $0) }
        var runners: [any ActionRunner] = [
            MediaControl(scripter: scripter), RemindersActions(store: eventStore), CalendarActions(store: eventStore),
            AppActions(workspace: SystemWorkspace()), SpotlightFiles(search: SystemMetadataSearch()),
            VolumeControl(audio: CoreAudioOutput()), timers, repeating, saved, ClipboardActions(board: SystemPasteboard()),
            BrowserTabs(scripter: browser),
        ]
        // In Debug these answer "unavailable" unless the real hands are asked for.
        if fakeEvents == nil {
            runners += [AppControl(workspace: SystemWorkspace(), windows: SystemWindows(), control: SystemAppControl(), browser: browser),
                        ScreenControl(windows: SystemWindows(), workspace: SystemWorkspace(), screen: SystemScreenControl()),
                        WindowActions(system: SystemWindows()), MacControl(mac: RealMac()), ShortcutActions(shortcuts: SystemShortcuts()),
                        NoteActions(notes: SystemNotes()),
                        PeopleActions(book: SystemContacts(), messages: SystemMessages(), mail: SystemMail()),
                        MailActions(mail: SystemMail()),
                        ScreenActions(screen: SystemScreen()),
                        WebActions(web: WebFetcher(), workspace: SystemWorkspace(), location: SystemLocation())]
        }
        if fakeEvents == nil {
            headsUp = HeadsUp(store: eventStore, isBusy: busy) { tell($0.line, $0.aloud) }
            headsUp?.start()
        }
        let executor = Executor(
            brain: client, runners: runners, confirm: confirm, audit: audit, undo: undo,
            activeTurn: { [weak store] in
                guard let store, let text = OwnerWords.request(store.turns) else { return nil }
                return (text, store.origin)
            },
            paused: { UserDefaults.standard.bool(forKey: Hands.pausedKey) },
            isCurrent: { [weak store] req in store?.activeRequestId == req.requestId },
            warn: tell)
        hands = Hands(executor: executor, confirm: confirm, audit: audit, undo: undo, fakeEvents: fakeEvents, fakeMedia: fakeMedia)
        controller.actionHandler = { n in
            switch n {
            case .actionRun(let r): Task { await executor.handle(r) }
            case .actionCancel(let id): executor.cancel(callId: id)
            default: break
            }
        }
        #if DEBUG
        debugProbe?.attachHands(hands)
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
