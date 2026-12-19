import Testing
import Foundation
@testable import Orion

@Suite(.serialized) struct OllamaSupervisorLiveTests {
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: OllamaEnv.binary)))
    func startsPrivateServerAndStops() async throws {
        let paths = OrionPaths(home: try makeTempHome(), debug: true); try paths.ensureDirectories()
        let s = OllamaSupervisor(paths: paths)
        await s.start()
        guard case .running(let url) = s.state else { Issue.record("state \(s.state)"); return }
        #expect(url.host == "127.0.0.1" && url.port != 11434)
        #expect(PidFile(url: paths.ollamaPidFile).read() != nil)
        await s.stop()
        #expect(s.state == .stopped && PidFile(url: paths.ollamaPidFile).read() == nil)
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: OllamaEnv.binary)))
    func restartsOnTheSamePortAfterACrash() async throws {
        let paths = OrionPaths(home: try makeTempHome(), debug: true); try paths.ensureDirectories()
        let s = OllamaSupervisor(paths: paths)
        var exits = 0
        s.onUnexpectedExit = { exits += 1 }
        await s.start()
        guard case .running(let url) = s.state else { Issue.record("state \(s.state)"); return }
        let first = try #require(PidFile(url: paths.ollamaPidFile).read()).pid
        killpg(first, SIGKILL)  // our private server's own group only
        try await waitUntil(10) {
            exits == 1 && s.state == .running(url) && PidFile(url: paths.ollamaPidFile).read().map { $0.pid != first } == true
        }
        await s.stop()
        #expect(s.state == .stopped && PidFile(url: paths.ollamaPidFile).read() == nil)
    }
}

@Suite struct OllamaSupervisorFailureTests {
    @Test func serverThatNeverComesUpFailsWithoutAnUnexpectedExit() async throws {
        let home = try makeTempHome()
        let paths = OrionPaths(home: home, debug: true); try paths.ensureDirectories()
        let fake = home.appending(path: "fake-ollama")
        try "#!/bin/sh\nexit 1\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let s = OllamaSupervisor(paths: paths, binary: fake.path)
        var exits = 0
        s.onUnexpectedExit = { exits += 1 }
        await s.start()
        try await Task.sleep(for: .milliseconds(200))  // let any queued exit handlers run
        #expect(s.state == .failed("Ollama didn't start. See ollama.log in the Orion logs folder."))
        #expect(exits == 0 && PidFile(url: paths.ollamaPidFile).read() == nil)
    }
}
