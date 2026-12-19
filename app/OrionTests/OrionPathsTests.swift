import Foundation
import Testing
@testable import Orion

@Suite struct OrionPathsTests {
    @Test func releasePaths() {
        let p = OrionPaths(home: URL(filePath: "/Users/x"), debug: false)
        #expect(p.dataDir.path == "/Users/x/Library/Application Support/Orion")
        #expect(p.logsDir.path == "/Users/x/Library/Logs/Orion")
        #expect(p.brainPython.path == "/Users/x/Library/Application Support/Orion/brain/.venv/bin/python")
        #expect(p.kvCacheDir.path == "/Users/x/Library/Application Support/Orion/ollama/kv-v1")
    }
    @Test func debugPathsAreSeparate() {
        let p = OrionPaths(home: URL(filePath: "/Users/x"), debug: true)
        #expect(p.dataDir.lastPathComponent == "Orion-Debug" && p.logsDir.lastPathComponent == "Orion-Debug")
    }
    @Test func directoriesArePrivate() throws {
        let p = OrionPaths(home: try makeTempHome(), debug: true)
        try p.ensureDirectories()
        let mode = try FileManager.default.attributesOfItem(atPath: p.dataDir.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }
    @Test func testsDoNotStartTheApp() { #expect(AppEnvironment.isRunningTests) }
}
