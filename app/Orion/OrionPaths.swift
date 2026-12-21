import Foundation

struct OrionPaths: Equatable, Sendable {
    let home: URL
    let dataDir: URL
    let logsDir: URL

    init(home: URL, debug: Bool) {
        let name = debug ? "Orion-Debug" : "Orion"
        self.home = home
        self.dataDir = home.appending(path: "Library/Application Support/\(name)", directoryHint: .isDirectory)
        self.logsDir = home.appending(path: "Library/Logs/\(name)", directoryHint: .isDirectory)
    }

    static var current: OrionPaths {
        OrionPaths(home: FileManager.default.homeDirectoryForCurrentUser, debug: AppEnvironment.isDebugBuild)
    }

    var importsDir: URL { dataDir.appending(path: "imports", directoryHint: .isDirectory) }
    var kvCacheDir: URL { dataDir.appending(path: "ollama/kv-v1", directoryHint: .isDirectory) }
    var runDir: URL { dataDir.appending(path: "run", directoryHint: .isDirectory) }
    var auditDir: URL { dataDir.appending(path: "audit", directoryHint: .isDirectory) }
    var voiceDir: URL { dataDir.appending(path: "voice", directoryHint: .isDirectory) }
    var signingDir: URL { dataDir.appending(path: "signing", directoryHint: .isDirectory) }
    var brainPython: URL { dataDir.appending(path: "brain/.venv/bin/python") }
    var ollamaPidFile: URL { runDir.appending(path: "ollama.pid") }
    var appLockFile: URL { runDir.appending(path: "app.lock") }

    func ensureDirectories() throws {
        let fm = FileManager.default
        for dir in [dataDir, importsDir, kvCacheDir, runDir, signingDir, voiceDir, auditDir, logsDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            // Intermediate directories (ollama/) and pre-existing ones may not be 0700.
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
        try fm.setAttributes([.posixPermissions: 0o700],
                             ofItemAtPath: kvCacheDir.deletingLastPathComponent().path)
    }
}
