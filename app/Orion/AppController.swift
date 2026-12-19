import AppKit
import Observation

@Observable
final class AppController {
    let paths: OrionPaths
    let ollama: OllamaSupervisor
    let brain: BrainSupervisor
    let client: BrainClient
    private(set) var status: StatusResult?
    private(set) var warnings: [String] = []
    @ObservationIgnored var chatHandler: ((BrainNotification) -> Void)?
    @ObservationIgnored var importHandler: ((BrainNotification) -> Void)?
    @ObservationIgnored var connectionLostHandlers: [() -> Void] = []

    @ObservationIgnored private var lock: SingleInstanceLock?
    @ObservationIgnored private var currentPort = 0
    @ObservationIgnored private var currentToken = ""
    @ObservationIgnored private var warningTask: Task<Void, Never>?
    @ObservationIgnored private var reconnecting = false
    @ObservationIgnored private var shuttingDown = false

    init(paths: OrionPaths = .current) {
        self.paths = paths
        self.ollama = OllamaSupervisor(paths: paths)
        self.brain = BrainSupervisor(paths: paths)
        self.client = BrainClient()
    }

    var statusLine: String { AppStatus.line(status: status, brain: brain.state, ollama: ollama.state) }

    func launch() async {
        try? FileManager.default.createDirectory(at: paths.runDir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard let lock = SingleInstanceLock.acquire(paths.appLockFile) else {
            let alert = NSAlert()
            alert.messageText = "Orion is already running."
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        self.lock = lock
        try? paths.ensureDirectories()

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
        guard case .running(let url) = ollama.state else { return }
        guard let r = try? await brain.start(ollamaURL: url) else { return }
        await connectClient(port: r.port, token: r.token)
    }

    func shutdown() async {
        shuttingDown = true
        warningTask?.cancel()
        client.onDisconnect = nil
        client.disconnect()
        await brain.stop()
        await ollama.stop()
        lock?.release()
        lock = nil
    }

    // MARK: - Internals

    private func connectClient(port: Int, token: String) async {
        currentPort = port
        currentToken = token
        do {
            try await client.connect(port: port, token: token)
            status = try? await client.call("status.get", EmptyParams(), as: StatusResult.self)
        } catch {
            status = nil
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
        case .unknown:
            break
        }
    }

    private func handleDisconnect() {
        guard !shuttingDown else { return }
        for h in connectionLostHandlers { h() }
        guard case .ready = brain.state, !reconnecting else { return }
        reconnecting = true
        let port = currentPort, token = currentToken
        Task { @MainActor in
            let r = Reconnector(
                brainIsReady: { [brain] in if case .ready = brain.state { return true } else { return false } },
                connect: { [client] in try await client.connect(port: port, token: token) })
            let ok = await r.run()
            reconnecting = false
            if ok { status = try? await client.call("status.get", EmptyParams(), as: StatusResult.self) }
        }
    }

    private func startWarningLoop() {
        warningTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let w = await SharedOllamaCheck.run()
                guard let self else { return }
                self.warnings = w.map { [$0] } ?? []
                try? await Task.sleep(for: .seconds(600))
            }
        }
    }
}
