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
    @Test func ownProcessGroup() async throws {
        let p = try Spawn.launch(executable: "/bin/sleep", arguments: ["5"], environment: [:], logFile: try makeTempHome().appending(path: "s.log"), newProcessGroup: true)
        #expect(getpgid(p.pid) == p.pid)
        p.signalGroup(SIGKILL)
        #expect(await p.waitForExit(timeout: .seconds(2)) != nil)
    }
}
