import Testing
import Foundation
@testable import Orion

@Suite struct SpawnTests {
    @Test func logsAndExitStatus() async throws {
        let log = try makeTempHome().appending(path: "x.log")
        let p = try Spawn.launch(executable: "/bin/sh", arguments: ["-c", "echo hi; echo err >&2; exit 3"],
                                 environment: ["PATH": "/usr/bin:/bin"], logFile: log, newProcessGroup: true)
        #expect(await p.waitForExit(timeout: .seconds(5)) == 3)
        #expect(try String(contentsOf: log, encoding: .utf8) == "hi\nerr\n")
    }
    @Test func environmentIsExactlyWhatWasPassed() async throws {
        let log = try makeTempHome().appending(path: "env.log")
        let p = try Spawn.launch(executable: "/usr/bin/env", arguments: [], environment: ["A": "1"], logFile: log, newProcessGroup: false)
        _ = await p.waitForExit(timeout: .seconds(5))
        #expect(try String(contentsOf: log, encoding: .utf8) == "A=1\n")
    }
    @Test func killGroupOnExitReapsAnOrphanedChild() async throws {
        // Like `ollama serve` crashing and leaving its model runner (~7 GB) in the group.
        let home = try makeTempHome()
        let marker = home.appending(path: "child.pid")
        let script = "/bin/sleep 300 & echo $! > '\(marker.path)'; /bin/sleep 0.5; exit 0"
        let p = try Spawn.launch(executable: "/bin/sh", arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"],
                                 logFile: home.appending(path: "g.log"), newProcessGroup: true)
        p.killGroupOnExit = true
        #expect(await p.waitForExit(timeout: .seconds(5)) == 0)
        let child = pid_t(try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))!
        try await waitUntil(2) { kill(child, 0) != 0 }
        #expect(kill(child, 0) != 0)
    }
    @Test func ownProcessGroup() async throws {
        let p = try Spawn.launch(executable: "/bin/sleep", arguments: ["5"], environment: [:], logFile: try makeTempHome().appending(path: "s.log"), newProcessGroup: true)
        #expect(getpgid(p.pid) == p.pid)
        p.signalGroup(SIGKILL)
        #expect(await p.waitForExit(timeout: .seconds(2)) != nil)
    }
    @Test func childGetsDefaultSigtermWhenTheAppIgnoresAndBlocksIt() async throws {
        // Task 23 sets SIGTERM to SIG_IGN; SIG_IGN and the thread's mask survive exec.
        let log = try makeTempHome().appending(path: "t.log")
        let old = Darwin.signal(SIGTERM, SIG_IGN)
        var block = sigset_t(), saved = sigset_t()
        sigemptyset(&block); sigaddset(&block, SIGTERM)
        pthread_sigmask(SIG_BLOCK, &block, &saved)
        let p = try Spawn.launch(executable: "/bin/sleep", arguments: ["30"], environment: [:], logFile: log, newProcessGroup: true)
        pthread_sigmask(SIG_SETMASK, &saved, nil)
        Darwin.signal(SIGTERM, old)
        p.signal(SIGTERM)
        #expect(await p.waitForExit(timeout: .seconds(3)) == 128 + SIGTERM)
        p.signal(SIGKILL)  // no-op after the reap
    }
}
