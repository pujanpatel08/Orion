import Testing
import Foundation
@testable import Orion

@Suite struct PidFileTests {
    @Test func reapsMatchingProcess() async throws {
        let home = try makeTempHome()
        let p = try Spawn.launch(executable: "/bin/sleep", arguments: ["60"], environment: [:], logFile: home.appending(path: "s.log"), newProcessGroup: true)
        let f = PidFile(url: home.appending(path: "x.pid")); try f.write(p.pid)
        #expect(f.read()?.start == PidFile.startTime(of: p.pid))
        #expect(await f.reapStale(expectedExecutable: "/bin/sleep", grace: .seconds(1)))
        #expect(await p.waitForExit(timeout: .seconds(2)) != nil)
        #expect(f.read() == nil)
    }
    @Test func leavesUnrelatedProcessAlone() async throws {
        let home = try makeTempHome()
        let p = try Spawn.launch(executable: "/bin/sleep", arguments: ["60"], environment: [:], logFile: home.appending(path: "s.log"), newProcessGroup: true)
        let f = PidFile(url: home.appending(path: "x.pid")); try f.write(p.pid)
        #expect(await f.reapStale(expectedExecutable: "/Applications/Ollama.app/Contents/Resources/ollama") == false)
        #expect(!p.hasExited)
        p.signal(SIGKILL)
    }
    @Test func leavesSamePathWithDifferentStartTimeAlone() async throws {
        let home = try makeTempHome()
        let p = try Spawn.launch(executable: "/bin/sleep", arguments: ["60"], environment: [:], logFile: home.appending(path: "s.log"), newProcessGroup: true)
        let f = PidFile(url: home.appending(path: "x.pid"))
        let real = try #require(PidFile.startTime(of: p.pid))
        try "\(p.pid) \(real.sec - 100) \(real.usec)\n".write(to: f.url, atomically: true, encoding: .utf8)
        #expect(await f.reapStale(expectedExecutable: "/bin/sleep", grace: .seconds(1)) == false)
        #expect(!p.hasExited && f.read() == nil)
        p.signal(SIGKILL)
    }
    @Test func deadPidIsCleanedUp() async throws {
        let f = PidFile(url: try makeTempHome().appending(path: "x.pid")); try "999999 1 0\n".write(to: f.url, atomically: true, encoding: .utf8)
        #expect(await f.reapStale(expectedExecutable: "/bin/sleep") == false)
        #expect(f.read() == nil)
    }
}
