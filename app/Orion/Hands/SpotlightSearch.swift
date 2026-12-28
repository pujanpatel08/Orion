import Foundation

/// find_files: Spotlight search by name, kind and age, in the home folder only, top 10.
final class SpotlightFiles: ActionRunner {
    let tools: Set<String> = ["find_files"]
    static let limit = 10

    private let search: any MetadataSearch
    private let home: URL
    static let folderPool = 400   // ranked, so the owner's own folder is not lost among a project's insides
    static let projectLimit = 60

    init(search: any MetadataSearch, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.search = search
        self.home = home
    }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        let query = req.args["query"]?.string ?? ""
        let kind = req.args["kind"]?.string ?? "any"
        var days: Int?
        if case .number(let n)? = req.args["modified_within_days"] { days = Int(n) }
        if kind == "project" {
            let all = await Task.detached { [home] in Folders.projects(home: home) }.value
            let want = Folders.key(query)
            let hits = all.filter { want.isEmpty || Folders.key($0.lastPathComponent).contains(want) }
            return RunOutcome(result: .object(["files": .array(hits.prefix(Self.projectLimit).map { Self.describe($0) })]), undo: nil)
        }
        let folder = kind == "folder" && !query.isEmpty
        // "flappy bird" also finds Flappy_Bird.
        let text = folder ? query.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: "*") : query
        var urls = await search.search(query: text, kind: kind, modifiedWithinDays: days, scope: home, limit: folder ? Self.folderPool : Self.limit)
        if folder { urls = Folders.rank(urls, query: query, home: home) }
        let root = ActionPolicy.normpath(home.path)
        let items: [JSONValue] = urls.filter { $0.isFileURL && ActionPolicy.normpath($0.path).hasPrefix(root + "/") }
            .prefix(Self.limit).map { Self.describe($0) }
        return RunOutcome(result: .object(["files": .array(items)]), undo: nil)
    }

    static func describe(_ url: URL) -> JSONValue {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey, .localizedTypeDescriptionKey])
        var o: [String: JSONValue] = [
            "name": .string(url.lastPathComponent),
            "path": .string((url.path as NSString).abbreviatingWithTildeInPath),
        ]
        if let kind = values?.localizedTypeDescription { o["kind"] = .string(kind) }
        if let d = values?.contentModificationDate { o["modified"] = .string(ISO8601DateFormatter().string(from: d)) }
        return .object(o)
    }
}

/// The real search: NSMetadataQuery scoped to the home folder, with a 3 second timeout.
final class SystemMetadataSearch: MetadataSearch {
    var timeout: Duration = .seconds(3)
    private var live: NSMetadataQuery?

    func search(query: String, kind: String, modifiedWithinDays: Int?, scope: URL, limit: Int) async -> [URL] {
        let q = NSMetadataQuery()
        q.predicate = Self.predicate(query: query, kind: kind, modifiedWithinDays: modifiedWithinDays)
        q.searchScopes = [NSMetadataQueryUserHomeScope]
        q.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemFSContentChangeDateKey, ascending: false)]
        live = q
        let center = NotificationCenter.default
        let latch = Latch()
        let token = center.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { _ in
            MainActor.assumeIsolated { latch.finish() }
        }
        q.start()
        let timer = Task { [timeout] in
            try? await Task.sleep(for: timeout)
            latch.finish()
        }
        await latch.wait()
        timer.cancel()
        center.removeObserver(token)
        q.disableUpdates()
        q.stop()
        live = nil
        var out: [URL] = []
        for i in 0..<min(q.resultCount, limit * 3) {
            if let item = q.result(at: i) as? NSMetadataItem, let path = item.value(forAttribute: NSMetadataItemPathKey) as? String {
                out.append(URL(filePath: path))
            }
        }
        return out
    }

    static func predicate(query: String, kind: String, modifiedWithinDays: Int?) -> NSPredicate {
        var parts: [NSPredicate] = []
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty && text != "*" {
            parts.append(NSCompoundPredicate(orPredicateWithSubpredicates: [
                NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, "*\(text)*"),
                NSPredicate(format: "%K LIKE[cd] %@", "kMDItemTextContent", text),
            ]))
        }
        switch kind {
        case "pdf": parts.append(NSPredicate(format: "%K == %@", "kMDItemContentType", "com.adobe.pdf"))
        case "image": parts.append(NSPredicate(format: "%K == %@", "kMDItemContentTypeTree", "public.image"))
        case "document": parts.append(NSCompoundPredicate(orPredicateWithSubpredicates: [
            NSPredicate(format: "%K == %@", "kMDItemContentTypeTree", "public.text"),
            NSPredicate(format: "%K == %@", "kMDItemContentTypeTree", "public.composite-content"),
            NSPredicate(format: "%K == %@", "kMDItemContentTypeTree", "public.presentation"),
            NSPredicate(format: "%K == %@", "kMDItemContentTypeTree", "public.spreadsheet"),
        ]))
        case "folder": parts.append(NSPredicate(format: "%K == %@", "kMDItemContentType", "public.folder"))
        case "app": parts.append(NSPredicate(format: "%K == %@", "kMDItemContentType", "com.apple.application-bundle"))
        default: break
        }
        if let days = modifiedWithinDays {
            let since = Date().addingTimeInterval(-Double(days) * 86400)
            parts.append(NSPredicate(format: "%K >= %@", NSMetadataItemFSContentChangeDateKey, since as NSDate))
        }
        if parts.isEmpty { parts.append(NSPredicate(format: "%K LIKE %@", NSMetadataItemFSNameKey, "*")) }
        // NSMetadataQuery throws on an "and" of one condition, and AppKit swallows that: the action would never end.
        return parts.count == 1 ? parts[0] : NSCompoundPredicate(andPredicateWithSubpredicates: parts)
    }
}

/// Lets one waiter wait until `finish` is called, whichever comes first, the query or the timeout.
private final class Latch {
    private var done = false
    private var waiter: CheckedContinuation<Void, Never>?

    func wait() async {
        if done { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func finish() {
        guard !done else { return }
        done = true
        waiter?.resume()
        waiter = nil
    }
}
