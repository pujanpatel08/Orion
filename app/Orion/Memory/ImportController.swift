import Foundation
import Observation

struct ImportProgress: Equatable {
    let jobId: String
    var done: Int
    var total: Int
}

enum ImportStageError: Error, Equatable, LocalizedError {
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .tooLarge: "That file is over 25 MB. Orion imports smaller files only."
        }
    }
}

/// Copies files the owner picks into the private imports folder, starts brain import jobs on
/// those copies, follows their progress and deletes each copy when its job ends.
@Observable
final class ImportController {
    static let maxSourceBytes = 25_000_000

    private(set) var progress: ImportProgress?
    /// The last failed import's message, shown in the menu until the next import starts.
    private(set) var lastError: String?
    /// Called on `import.done` with the number of facts waiting for review.
    @ObservationIgnored var onDone: ((Int) -> Void)?

    @ObservationIgnored private let paths: OrionPaths
    @ObservationIgnored private let brain: any BrainRPC
    @ObservationIgnored private var staged: [String: URL] = [:]

    init(paths: OrionPaths, brain: any BrainRPC) {
        self.paths = paths
        self.brain = brain
    }

    static func stagedName(for source: URL, now: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return "\(f.string(from: now))-\(safeName(source.lastPathComponent))"
    }

    /// Every character outside [A-Za-z0-9._-] becomes "-", runs of "-" collapse, and the name
    /// is cut to 80 characters keeping its extension.
    private static func safeName(_ name: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        var out = ""
        for ch in name {
            let c: Character = allowed.contains(ch) ? ch : "-"
            if c == "-", out.last == "-" { continue }
            out.append(c)
        }
        if out.isEmpty { out = "file" }
        guard out.count > 80 else { return out }
        let ext = (out as NSString).pathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        return String(out.prefix(max(1, 80 - suffix.count))) + suffix
    }

    func stage(file: URL, now: Date = .now) throws -> URL {
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
        if size > Self.maxSourceBytes { throw ImportStageError.tooLarge }
        return try write(Data(contentsOf: file), named: Self.stagedName(for: file, now: now))
    }

    func stage(pastedText: String, now: Date = .now) throws -> URL {
        let data = Data(pastedText.utf8)
        if data.count > Self.maxSourceBytes { throw ImportStageError.tooLarge }
        return try write(data, named: Self.stagedName(for: URL(filePath: "paste.txt"), now: now))
    }

    private func write(_ data: Data, named name: String) throws -> URL {
        try paths.ensureDirectories()
        let dest = paths.importsDir.appending(path: name)
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        guard fm.createFile(atPath: dest.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return dest
    }

    func start(file: URL, kind: ImportKind) async throws -> String {
        try await start(staged: stage(file: file), kind: kind)
    }

    func start(pastedText: String) async throws -> String {
        try await start(staged: stage(pastedText: pastedText), kind: .dump)
    }

    private func start(staged url: URL, kind: ImportKind) async throws -> String {
        lastError = nil
        do {
            let r = try await brain.call("import.start", ImportStartParams(path: url.path, kind: kind),
                                         as: ImportStartResult.self)
            staged[r.jobId] = url
            return r.jobId
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func handle(_ n: BrainNotification) {
        switch n {
        case .importProgress(let jobId, let done, let total):
            progress = ImportProgress(jobId: jobId, done: done, total: total)
        case .importDone(let jobId, let pending):
            finish(jobId)
            onDone?(pending)
        case .importError(let jobId, let message):
            finish(jobId)
            lastError = message
        default:
            break
        }
    }

    /// The brain may have restarted; a live job's next `import.progress` brings the line back.
    func connectionLost() {
        progress = nil
    }

    /// Deletes every staged copy. Called at launch, before the brain starts, so nothing reads them.
    func purgeStaged() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: paths.importsDir.path) else { return }
        for name in names { try? fm.removeItem(at: paths.importsDir.appending(path: name)) }
        staged.removeAll()
    }

    private func finish(_ jobId: String) {
        if progress?.jobId == jobId { progress = nil }
        if let url = staged.removeValue(forKey: jobId) { try? FileManager.default.removeItem(at: url) }
    }
}
