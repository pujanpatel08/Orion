import Foundation
import Testing
@testable import Orion

@Suite struct ImportControllerTests {
    let now = ISO8601DateFormatter().date(from: "2026-12-19T14:30:00Z")!
    @Test func stagedNameIsSafe() {
        #expect(ImportController.stagedName(for: URL(filePath: "/Users/x/Downloads/My Claude Export (1).zip"), now: now) == "20261219-143000-My-Claude-Export-1-.zip")
    }
    @Test func stageCopiesIntoImports() throws {
        let paths = OrionPaths(home: try makeTempHome(), debug: true); try paths.ensureDirectories()
        let src = paths.home.appending(path: "about.md"); try "hello".write(to: src, atomically: true, encoding: .utf8)
        let dest = try ImportController(paths: paths, brain: FakeBrain()).stage(file: src, now: now)
        #expect(dest.deletingLastPathComponent().standardizedFileURL == paths.importsDir.standardizedFileURL)
        #expect(try String(contentsOf: dest, encoding: .utf8) == "hello")
        #expect((try FileManager.default.attributesOfItem(atPath: dest.path)[.posixPermissions] as? Int) == 0o600)
    }
    @Test func startSendsTheStagedPath() async throws {
        let paths = OrionPaths(home: try makeTempHome(), debug: true); try paths.ensureDirectories()
        let src = paths.home.appending(path: "e.zip"); try Data([0x50, 0x4b]).write(to: src)
        let b = FakeBrain(); b.replies = ["import.start": .success(#"{"job_id":"j1"}"#)]
        #expect(try await ImportController(paths: paths, brain: b).start(file: src, kind: .claudeExport) == "j1")
        #expect(b.calls[0].params.contains(#""kind":"claude_export""#) && b.calls[0].params.contains(paths.importsDir.path))
    }
    @Test func rejectsHugeFile() throws {
        let paths = OrionPaths(home: try makeTempHome(), debug: true); try paths.ensureDirectories()
        let src = paths.home.appending(path: "huge.zip"); FileManager.default.createFile(atPath: src.path, contents: nil)
        let h = try FileHandle(forWritingTo: src); try h.truncate(atOffset: UInt64(ImportController.maxSourceBytes) + 1); try h.close()
        #expect(throws: ImportStageError.tooLarge) { try ImportController(paths: paths, brain: FakeBrain()).stage(file: src, now: now) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: paths.importsDir.path).isEmpty)
    }
    @Test func stagedCopyRemovedWhenJobEnds() async throws {
        let paths = OrionPaths(home: try makeTempHome(), debug: true); try paths.ensureDirectories()
        let src = paths.home.appending(path: "about.md"); try "hello".write(to: src, atomically: true, encoding: .utf8)
        let b = FakeBrain(); b.replies = ["import.start": .success(#"{"job_id":"j1"}"#)]
        let c = ImportController(paths: paths, brain: b)
        _ = try await c.start(file: src, kind: .aboutMe)
        c.handle(.importProgress(jobId: "j1", done: 1, total: 2))
        #expect(c.progress == ImportProgress(jobId: "j1", done: 1, total: 2))
        c.handle(.importError(jobId: "j1", message: "Import failed. See brain.log in the Orion logs folder."))
        #expect(c.progress == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: paths.importsDir.path).isEmpty)
        b.replies = ["import.start": .failure(.rpc(code: -32602, message: "not a zip file"))]
        await #expect(throws: BrainClientError.self) { try await c.start(file: src, kind: .aboutMe) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: paths.importsDir.path).isEmpty)
    }
    @Test func connectionLossClearsProgress() throws {
        let paths = OrionPaths(home: try makeTempHome(), debug: true); try paths.ensureDirectories()
        let c = ImportController(paths: paths, brain: FakeBrain())
        c.handle(.importProgress(jobId: "j1", done: 1, total: 3)); c.connectionLost()
        #expect(c.progress == nil)
    }
}
