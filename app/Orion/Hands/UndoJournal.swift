import Foundation

/// The last few undoable actions, newest last, kept on disk so "undo that" survives a restart.
@Observable
final class UndoJournal {
    private(set) var records: [UndoRecord] = []
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let limit: Int

    init(file: URL, limit: Int = 20) {
        self.file = file
        self.limit = limit
        if let data = try? Data(contentsOf: file), let r = try? JSONDecoder().decode([UndoRecord].self, from: data) {
            records = Array(r.filter { $0.kind != .restoreClipboard }.suffix(limit))
            // An older file may still hold clipboard text: rewrite it without that straight away.
            if r.contains(where: { $0.kind == .restoreClipboard }) { save() }
        }
    }

    func push(_ r: UndoRecord) {
        records.append(r)
        if records.count > limit { records.removeFirst(records.count - limit) }
        save()
    }

    /// Reverses the newest record with the first runner that handles its kind. Returns what was
    /// undone, or nil when there was nothing to undo, no runner handles it, or reversing failed.
    func popAndInvert(using runners: [any ActionRunner]) async -> String? {
        guard let rec = records.last, let runner = runners.first(where: { $0.undoKinds.contains(rec.kind) }) else { return nil }
        records.removeLast()
        save()
        do {
            try await runner.invert(rec)
            return rec.summary
        } catch {
            return nil
        }
    }

    private func save() {
        let fm = FileManager.default
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        // Old clipboard text stays in memory: it can be a password or anything private.
        guard let data = try? JSONEncoder().encode(records.filter { $0.kind != .restoreClipboard }) else { return }
        try? data.write(to: file, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
