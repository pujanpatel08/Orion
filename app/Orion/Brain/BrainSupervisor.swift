import Foundation
import Observation
import Darwin

@Observable
final class BrainSupervisor {
    enum State: Equatable { case stopped, starting, ready(port: Int), restarting, gaveUp, missingVenv }
    struct StartError: Error, Equatable { let message: String }

    private(set) var state: State = .stopped
    @ObservationIgnored var onRestart: ((Int, String) -> Void)?

    @ObservationIgnored private let paths: OrionPaths
    @ObservationIgnored private let python: URL?
    @ObservationIgnored private let timeZone: () -> String
    @ObservationIgnored private var process: SpawnedProcess?
    @ObservationIgnored private var stdinHandle: FileHandle?
    @ObservationIgnored private var stdoutHandle: FileHandle?
    @ObservationIgnored private var ollamaURL: URL?
    @ObservationIgnored private var policy = RestartPolicy()
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var healthyGeneration = -1

    init(paths: OrionPaths, python: URL? = nil, timeZone: @escaping () -> String = { TimeZone.current.identifier }) {
        self.paths = paths
        self.python = python
        self.timeZone = timeZone
    }

    func start(ollamaURL: URL) async throws -> (port: Int, token: String) {
        stopping = false
        self.ollamaURL = ollamaURL
        policy = RestartPolicy()
        state = .starting
        guard FileManager.default.isExecutableFile(atPath: (python ?? paths.brainPython).path) else {
            state = .missingVenv
            throw StartError(message: "The brain's Python environment is missing.")
        }
        do {
            let r = try await launchOnce()
            state = .ready(port: r.port)
            return r
        } catch {
            await killProcess()
            if !stopping { state = .gaveUp }
            throw error
        }
    }

    func stop() async {
        stopping = true
        generation += 1
        let p = process
        process = nil
        try? stdinHandle?.close()
        stdinHandle = nil
        if let p {
            if await p.waitForExit(timeout: .seconds(3)) == nil {
                p.signal(SIGTERM)
                if await p.waitForExit(timeout: .seconds(2)) == nil {
                    p.signal(SIGKILL)
                    _ = await p.waitForExit(timeout: .seconds(2))
                }
            }
        }
        stdoutHandle = nil
        state = .stopped
    }

    // MARK: - Internals

    private func launchOnce() async throws -> (port: Int, token: String) {
        guard let ollamaURL else { throw StartError(message: "No Ollama URL.") }
        let token = BrainToken.generate()
        let handshake = BrainHandshake(token: token, ollamaUrl: ollamaURL.absoluteString,
                                       dataDir: paths.dataDir.path, logDir: paths.logsDir.path,
                                       tz: timeZone(), model: OllamaEnv.model)
        let line = try handshake.jsonLine()

        let stdinPipe = Pipe(), stdoutPipe = Pipe()
        let readFD = stdinPipe.fileHandleForReading.fileDescriptor
        let writeFD = stdoutPipe.fileHandleForWriting.fileDescriptor
        _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let env = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                   "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"]
        let exe = (python ?? paths.brainPython).path
        let p: SpawnedProcess
        do {
            p = try Spawn.launch(executable: exe, arguments: ["-I", "-m", "orion_brain"], environment: env,
                                 logFile: paths.logsDir.appending(path: "brain.log"), newProcessGroup: false,
                                 stdinFD: readFD, stdoutFD: writeFD, workingDirectory: paths.dataDir)
        } catch {
            throw StartError(message: "Could not launch the brain.")
        }
        // The child owns these ends now; close ours so EOF reaches both sides.
        try? stdinPipe.fileHandleForReading.close()
        try? stdoutPipe.fileHandleForWriting.close()

        process = p
        stdinHandle = stdinPipe.fileHandleForWriting
        stdoutHandle = stdoutPipe.fileHandleForReading
        startedAt = Date()
        generation += 1
        let gen = generation
        p.onExit = { [weak self] _ in
            Task { @MainActor in self?.handleExit(generation: gen) }
        }

        try? stdinPipe.fileHandleForWriting.write(contentsOf: Data(line.utf8))

        let fd = stdoutPipe.fileHandleForReading.fileDescriptor
        let reader = Task.detached { Self.readFirstLine(fd) }
        let killer = Task {
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { p.signal(SIGKILL) }
        }
        let first = await reader.value
        killer.cancel()

        guard let first, let ready = try? RPCCoding.decoder.decode(BrainReady.self, from: Data(first.utf8)),
              ready.pid == Int(p.pid), !p.hasExited else {
            throw StartError(message: "The brain did not report ready.")
        }
        // Only a brain that reported ready can crash "unexpectedly". An exit before this point is
        // a failed launch that the caller handles (and counts) once; if handleExit counted it too,
        // RestartPolicy would give up after about half the allowed relaunches.
        healthyGeneration = gen
        return (ready.port, token)
    }

    private nonisolated static func readFirstLine(_ fd: Int32) -> String? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 256)
        while !buffer.contains(UInt8(ascii: "\n")) {
            let n = read(fd, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return nil }
            buffer.append(contentsOf: chunk[0..<n])
        }
        let end = buffer.firstIndex(of: UInt8(ascii: "\n"))!
        return String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)
    }

    private func killProcess() async {
        generation += 1
        let p = process
        process = nil
        try? stdinHandle?.close()
        stdinHandle = nil
        stdoutHandle = nil
        if let p {
            p.signal(SIGKILL)
            _ = await p.waitForExit(timeout: .seconds(2))
        }
    }

    private func handleExit(generation gen: Int) {
        guard !stopping, gen == generation, gen == healthyGeneration else { return }
        process = nil
        try? stdinHandle?.close()
        stdinHandle = nil
        stdoutHandle = nil
        state = .restarting
        scheduleRestart(uptime: Date().timeIntervalSince(startedAt))
    }

    private func scheduleRestart(uptime: TimeInterval) {
        guard let delay = policy.delayAfterCrash(at: Date(), uptime: uptime) else {
            state = .gaveUp
            return
        }
        let restartGen = generation
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !stopping, restartGen == generation else { return }
            do {
                let r = try await launchOnce()
                guard !stopping else { return }
                state = .ready(port: r.port)
                onRestart?(r.port, r.token)
            } catch {
                await killProcess()
                guard !stopping else { return }
                scheduleRestart(uptime: 0)
            }
        }
    }
}
