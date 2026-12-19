import Foundation
import Darwin

nonisolated final class SpawnedProcess: @unchecked Sendable {
    let pid: pid_t
    private let lock = NSLock()
    private var status: Int32?
    private var handler: (@Sendable (Int32) -> Void)?
    private var source: DispatchSourceProcess?

    fileprivate init(pid: pid_t) { self.pid = pid }

    var hasExited: Bool { lock.withLock { status != nil } }

    /// When the group leader exits, SIGKILL whatever is left in its process group (for
    /// example Ollama's ~7 GB model runner after `ollama serve` crashes). Done at reap time,
    /// under the lock: while any member is alive the kernel cannot reuse the group ID, and
    /// with no members left killpg just returns ESRCH.
    private var killGroup = false
    var killGroupOnExit: Bool {
        get { lock.withLock { killGroup } }
        set { lock.withLock { killGroup = newValue } }
    }

    var onExit: (@Sendable (Int32) -> Void)? {
        get { lock.withLock { handler } }
        set {
            let fire: Int32? = lock.withLock { handler = newValue; return status }
            if let fire, let newValue { newValue(fire) }
        }
    }

    fileprivate func startWatching() {
        let src = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
        src.setEventHandler { [self] in reap() }
        lock.withLock { source = src }
        src.resume()
        reap()  // covers a child that exited before the source was armed
    }

    private func reap() {
        // waitpid runs under the lock so signal() can never hit a PID the kernel
        // has already freed and handed to an unrelated process.
        let reaped: (code: Int32, cb: (@Sendable (Int32) -> Void)?)? = lock.withLock {
            guard status == nil else { return nil }
            var raw: Int32 = 0
            guard waitpid(pid, &raw, WNOHANG) == pid else { return nil }
            let code: Int32 = (raw & 0x7f) == 0 ? (raw >> 8) & 0xff : 128 + (raw & 0x7f)
            status = code
            if killGroup { _ = killpg(pid, SIGKILL) }
            source?.cancel(); source = nil
            return (code, handler)
        }
        if let reaped { reaped.cb?(reaped.code) }
    }

    func waitForExit(timeout: Duration) async -> Int32? {
        let deadline = ContinuousClock.now + timeout
        while true {
            if let s = lock.withLock({ status }) { return s }
            if ContinuousClock.now >= deadline { return nil }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// No-ops once the child has been reaped, because its PID may then belong to someone else.
    func signal(_ sig: Int32) { lock.withLock { if status == nil { _ = kill(pid, sig) } } }
    func signalGroup(_ sig: Int32) { lock.withLock { if status == nil { _ = killpg(pid, sig) } } }
}

nonisolated enum Spawn {
    struct Failure: Error { let errno: Int32 }

    static func launch(executable: String, arguments: [String], environment: [String: String],
                       logFile: URL, newProcessGroup: Bool,
                       stdinFD: Int32? = nil, stdoutFD: Int32? = nil,
                       workingDirectory: URL? = nil) throws -> SpawnedProcess {
        let logFD = open(logFile.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard logFD >= 0 else { throw Failure(errno: errno) }
        fchmod(logFD, 0o600)  // O_CREAT's mode does not apply to a log that already exists
        let nullFD = open("/dev/null", O_RDONLY | O_CLOEXEC)
        guard nullFD >= 0 else { close(logFD); throw Failure(errno: errno) }
        defer { close(logFD); close(nullFD) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdinFD ?? nullFD, 0)
        posix_spawn_file_actions_adddup2(&actions, stdoutFD ?? logFD, 1)
        posix_spawn_file_actions_adddup2(&actions, logFD, 2)

        if let workingDirectory {
            posix_spawn_file_actions_addchdir_np(&actions, workingDirectory.path)
        }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        var flags = Int32(POSIX_SPAWN_CLOEXEC_DEFAULT)
        if newProcessGroup {
            flags |= Int32(POSIX_SPAWN_SETPGROUP)
            posix_spawnattr_setpgroup(&attr, 0)
        }
        // Reset every signal to its default and clear the mask: SIG_IGN and the
        // calling thread's blocked set would otherwise survive exec (the app ignores
        // SIGTERM at the C level, and concurrency threads block signals), and the
        // child would then ignore the SIGTERM that stop() and reapStale send.
        flags |= Int32(POSIX_SPAWN_SETSIGDEF) | Int32(POSIX_SPAWN_SETSIGMASK)
        var allSignals = sigset_t(), noSignals = sigset_t()
        sigfillset(&allSignals); sigemptyset(&noSignals)
        posix_spawnattr_setsigdefault(&attr, &allSignals)
        posix_spawnattr_setsigmask(&attr, &noSignals)
        posix_spawnattr_setflags(&attr, Int16(flags))

        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &actions, &attr, argv, envp)
        guard rc == 0 else { throw Failure(errno: rc) }
        let p = SpawnedProcess(pid: pid)
        p.startWatching()
        return p
    }
}
