import Foundation
import Observation

@Observable
final class OllamaSupervisor {
    enum State: Equatable { case stopped, starting, running(URL), failed(String) }

    private(set) var state: State = .stopped
    private(set) var warnings: [String] = []
    @ObservationIgnored var onUnexpectedExit: (() -> Void)?

    @ObservationIgnored private let paths: OrionPaths
    @ObservationIgnored private let binary: String
    @ObservationIgnored private var process: SpawnedProcess?
    @ObservationIgnored private var port: UInt16 = 0
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var policy = RestartPolicy()
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var generation = 0

    static let failureMessage = "Ollama didn't start. See ollama.log in the Orion logs folder."

    init(paths: OrionPaths, binary: String = OllamaEnv.binary) {
        self.paths = paths
        self.binary = binary
    }

    func start() async {
        stopping = false
        state = .starting
        warnings = []
        let pidFile = PidFile(url: paths.ollamaPidFile)
        _ = await pidFile.reapStale(expectedExecutable: binary)

        for _ in 0..<2 {
            guard let newPort = try? PortPicker.freeLoopbackPort() else { continue }
            if await launch(on: newPort) {
                let url = URL(string: "http://127.0.0.1:\(newPort)")!
                await collectWarnings(url)
                state = .running(url)
                return
            }
            await kill()
        }
        state = .failed(Self.failureMessage)
    }

    func stop() async {
        stopping = true
        generation += 1
        let p = process
        process = nil
        if let p {
            p.signalGroup(SIGTERM)
            if await p.waitForExit(timeout: .seconds(6)) == nil {
                p.signalGroup(SIGKILL)
                _ = await p.waitForExit(timeout: .seconds(2))
            }
        }
        PidFile(url: paths.ollamaPidFile).remove()
        state = .stopped
    }

    // MARK: - Internals

    private func launch(on newPort: UInt16) async -> Bool {
        port = newPort
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let env = OllamaEnv.make(home: home, port: newPort, kvCacheDir: paths.kvCacheDir.path)
        let log = paths.logsDir.appending(path: "ollama.log")
        guard let p = try? Spawn.launch(executable: binary, arguments: ["serve"], environment: env,
                                        logFile: log, newProcessGroup: true) else { return false }
        process = p
        startedAt = Date()
        generation += 1
        let gen = generation
        try? PidFile(url: paths.ollamaPidFile).write(p.pid)
        p.onExit = { [weak self] _ in
            Task { @MainActor in self?.handleExit(generation: gen) }
        }
        return await waitHealthy(newPort, process: p)
    }

    private func waitHealthy(_ port: UInt16, process p: SpawnedProcess) async -> Bool {
        let url = URL(string: "http://127.0.0.1:\(port)/")!
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if p.hasExited { return false }
            if let body = await OllamaHTTP.get(url, timeout: 1), OllamaProbe.isHealthy(body: body) { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private func kill() async {
        generation += 1
        guard let p = process else { return }
        process = nil
        p.signalGroup(SIGKILL)
        _ = await p.waitForExit(timeout: .seconds(2))
        PidFile(url: paths.ollamaPidFile).remove()
    }

    private func collectWarnings(_ base: URL) async {
        var out: [String] = []
        if let d = await OllamaHTTP.get(base.appending(path: "api/version"), timeout: 2),
           let v = OllamaProbe.version(from: d), v != OllamaEnv.testedVersion {
            out.append("Ollama is version \(v); Orion was tested with \(OllamaEnv.testedVersion).")
        }
        if let d = await OllamaHTTP.get(base.appending(path: "api/tags"), timeout: 2),
           !OllamaProbe.hasModel(OllamaEnv.model, tagsJSON: d) {
            out.append("Model \(OllamaEnv.model) isn't downloaded. Pull it with Ollama.app; Orion never downloads models.")
        }
        warnings = out
    }

    private func handleExit(generation gen: Int) {
        guard !stopping, gen == generation else { return }
        process = nil
        PidFile(url: paths.ollamaPidFile).remove()
        let uptime = Date().timeIntervalSince(startedAt)
        guard let delay = policy.delayAfterCrash(at: Date(), uptime: uptime) else {
            state = .failed(Self.failureMessage)
            onUnexpectedExit?()
            return
        }
        state = .starting
        onUnexpectedExit?()
        let restartPort = port
        let restartGen = generation
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !stopping, restartGen == generation else { return }
            if await launch(on: restartPort) {
                state = .running(URL(string: "http://127.0.0.1:\(restartPort)")!)
            } else {
                await kill()
                state = .failed(Self.failureMessage)
            }
        }
    }
}
