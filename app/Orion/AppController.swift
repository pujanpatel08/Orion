import AppKit
import Observation

@Observable
final class AppController {
    let paths: OrionPaths
    let ollama: OllamaSupervisor
    let brain: BrainSupervisor
    let client: BrainClient
    let importer: ImportController
    let review = ReviewModel()
    private(set) var status: StatusResult?
    private(set) var warnings: [String] = []
    @ObservationIgnored var chatHandler: ((BrainNotification) -> Void)?
    @ObservationIgnored var actionHandler: ((BrainNotification) -> Void)?
    @ObservationIgnored var importHandler: ((BrainNotification) -> Void)?
    @ObservationIgnored var connectionLostHandlers: [() -> Void] = []
    /// Called after each successful (re)connect to the brain.
    @ObservationIgnored var onConnected: (() -> Void)?

    @ObservationIgnored private var lock: SingleInstanceLock?
    @ObservationIgnored private var currentPort = 0
    @ObservationIgnored private var currentToken = ""
    @ObservationIgnored private var warningTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectEpoch = -1  // epoch a Reconnector is running for
    @ObservationIgnored private var shuttingDown = false
    @ObservationIgnored private var sharedWarning: String?
    /// Bumped on every connectClient, so a Reconnector for an older connection stops
    /// instead of tearing down the newer one (BrainClient.connect disconnects first).
    @ObservationIgnored private var connectionEpoch = 0

    init(paths: OrionPaths = .current) {
        self.paths = paths
        self.ollama = OllamaSupervisor(paths: paths)
        self.brain = BrainSupervisor(paths: paths)
        self.client = BrainClient()
        self.importer = ImportController(paths: paths, brain: client)
    }

    var statusLine: String { AppStatus.line(status: status, brain: brain.state, ollama: ollama.state) }

    func launch() async {
        try? FileManager.default.createDirectory(at: paths.runDir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard let lock = SingleInstanceLock.acquire(paths.appLockFile) else {
            // shutdown() sees lock == nil and leaves the running instance's processes and
            // pidfile alone (ollama.stop() would otherwise delete the other instance's pidfile).
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = "Orion is already running."
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        self.lock = lock
        try? paths.ensureDirectories()
        // No import can be running before the brain starts, so leftover staged copies go now.
        importer.purgeStaged()

        client.onNotification = { [weak self] n in self?.route(n) }
        client.onDisconnect = { [weak self] in self?.handleDisconnect() }
        brain.onRestart = { [weak self] port, token in
            guard let self else { return }
            Task { @MainActor in await self.connectClient(port: port, token: token) }
        }
        // The Ollama restarts on the same port, and the brain re-warms (Task 15 NOTE), so no
        // brain restart is needed here.
        ollama.onUnexpectedExit = nil

        startWarningLoop()

        await ollama.start()
        refreshWarnings()
        guard !shuttingDown, case .running(let url) = ollama.state else { return }
        guard let r = try? await brain.start(ollamaURL: url), !shuttingDown else { return }
        await connectClient(port: r.port, token: r.token)
    }

    func shutdown() async {
        shuttingDown = true
        warningTask?.cancel()
        client.onDisconnect = nil
        client.disconnect()
        guard lock != nil else { return }  // never launched: another instance owns the children
        await brain.stop()
        await ollama.stop()
        lock?.release()
        lock = nil
    }

    /// The owner opened Orion: have the brain start loading the model while they type or talk.
    func wakeModel() {
        Task { [client] in _ = try? await client.call("model.wake", EmptyParams(), as: OkResult.self) }
    }

    // MARK: - Internals

    private func connectClient(port: Int, token: String) async {
        currentPort = port
        currentToken = token
        connectionEpoch += 1
        do {
            try await client.connect(port: port, token: token)
            status = try? await client.call("status.get", EmptyParams(), as: StatusResult.self)
            onConnected?()
        } catch {
            status = nil
            // A failed first connect (handshake timeout, brain slow to accept) gets the same
            // retries as a dropped socket, as long as the brain is still up on this port.
            startReconnect()
        }
    }

    private func route(_ n: BrainNotification) {
        switch n {
        case .statusChanged(let ollama, let gb):
            status = StatusResult(ollama: ollama, residentGb: gb, brainVersion: status?.brainVersion ?? "")
        case .chatDelta, .chatDone, .chatError:
            chatHandler?(n)
        case .importProgress, .importDone, .importError:
            importHandler?(n)
        case .actionRun, .actionCancel:
            actionHandler?(n)
        case .unknown:
            break
        }
    }

    private func handleDisconnect() {
        guard !shuttingDown else { return }
        for h in connectionLostHandlers { h() }
        startReconnect()
    }

    private func startReconnect() {
        let port = currentPort, token = currentToken, epoch = connectionEpoch
        guard !shuttingDown, brain.state == .ready(port: port), reconnectEpoch != epoch else { return }
        reconnectEpoch = epoch
        Task { @MainActor in
            // Ready means: the same brain we were connected to (same port), and no newer
            // connection (onRestart) has been made since. Otherwise a stale retry against the
            // old port would disconnect the fresh client.
            let r = Reconnector(
                brainIsReady: { [weak self] in
                    guard let self else { return false }
                    return !self.shuttingDown && self.connectionEpoch == epoch
                        && self.brain.state == .ready(port: port)
                },
                connect: { [client] in try await client.connect(port: port, token: token) })
            let ok = await r.run()
            if reconnectEpoch == epoch { reconnectEpoch = -1 }
            if ok, connectionEpoch == epoch {
                status = try? await client.call("status.get", EmptyParams(), as: StatusResult.self)
                onConnected?()
            }
        }
    }

    private func refreshWarnings() {
        warnings = ollama.warnings + (sharedWarning.map { [$0] } ?? [])
    }

    private func startWarningLoop() {
        warningTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let w = await SharedOllamaCheck.run()
                guard let self else { return }
                self.sharedWarning = w
                self.refreshWarnings()
                try? await Task.sleep(for: .seconds(600))
            }
        }
    }
}
