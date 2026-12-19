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
}
