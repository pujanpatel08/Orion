import Foundation
import Darwin

nonisolated struct ProcessStart: Equatable {
    let sec: UInt64
    let usec: UInt64
}

nonisolated struct PidFile {
    let url: URL

    func write(_ pid: pid_t) throws {
        guard let start = Self.startTime(of: pid) else { throw Spawn.Failure(errno: ESRCH) }
        let line = "\(pid) \(start.sec) \(start.usec)\n"
        try Data(line.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func read() -> (pid: pid_t, start: ProcessStart)? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let parts = text.split(whereSeparator: { $0 == " " || $0 == "\n" })
        guard parts.count == 3, let pid = Int32(parts[0]), pid > 0,
              let sec = UInt64(parts[1]), let usec = UInt64(parts[2]) else { return nil }
        return (pid, ProcessStart(sec: sec, usec: usec))
    }

    func remove() { try? FileManager.default.removeItem(at: url) }

    static func executablePath(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }

    static func startTime(of pid: pid_t) -> ProcessStart? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return ProcessStart(sec: info.pbi_start_tvsec, usec: info.pbi_start_tvusec)
    }

    /// Reaps a leftover server from a previous run. Always removes the file.
    /// Returns true only when a matching process was found and signalled.
    func reapStale(expectedExecutable: String, grace: Duration = .seconds(6)) async -> Bool {
        defer { remove() }
        guard let saved = read() else { return false }
        let pid = saved.pid
        guard Self.executablePath(of: pid) == expectedExecutable,
              Self.startTime(of: pid) == saved.start,
              getpgid(pid) == pid else { return false }
        killpg(pid, SIGTERM)
        let deadline = ContinuousClock.now + grace
        while ContinuousClock.now < deadline {
            if !Self.isRunning(pid, start: saved.start) { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        if Self.isRunning(pid, start: saved.start) { killpg(pid, SIGKILL) }
        return true
    }

    private static func isRunning(_ pid: pid_t, start: ProcessStart) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        guard info.pbi_status != UInt32(SZOMB) else { return false }
        return ProcessStart(sec: info.pbi_start_tvsec, usec: info.pbi_start_tvusec) == start
    }
}
