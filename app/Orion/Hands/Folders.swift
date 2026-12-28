import Foundation

/// Finding folders and projects by name. Spotlight lists every folder inside every project, so the
/// owner's own folders are ranked first: exact name, then the one nearest the home folder.
nonisolated enum Folders {
    /// Tool output nobody means by "my notes folder".
    private static let noise: Set<String> = ["library", "node_modules", "deriveddata", "build", "dist", "target", "venv", "site-packages", "pods", "__pycache__"]
    /// Where people keep code. Not Desktop, Documents or Downloads: reading those puts up a permission pop-up.
    static let roots = ["Developer", "Projects", "Code", "dev", "src", "repos", "Sites", "GitHub", "git"]
    private static let markers: Set<String> = [".git", "package.json", "pyproject.toml", "requirements.txt", "Cargo.toml", "go.mod", "Package.swift", "pom.xml", "build.gradle"]
    /// Halves of one project, so the folder around them is the project.
    private static let parts: Set<String> = ["backend", "frontend", "client", "server"]

    /// "Flappy_Bird", "flappy bird" and "FlappyBird" are one name.
    static func key(_ name: String) -> String {
        String(name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).unicodeScalars.filter(CharacterSet.alphanumerics.contains))
    }

    private static let iCloudDrive = ["Library", "Mobile Documents", "com~apple~CloudDocs"]

    static func rank(_ urls: [URL], query: String, home: URL) -> [URL] {
        let want = key(query), base = home.pathComponents.count
        return urls.filter { u in
            var inside = Array(u.pathComponents.dropFirst(base))
            if inside.starts(with: iCloudDrive) { inside.removeFirst(iCloudDrive.count) }
            return !inside.contains { $0.hasPrefix(".") || noise.contains($0.lowercased()) }
        }.sorted { a, b in
            let (x, y) = (score(a, want, base), score(b, want, base))
            return x == y ? a.path < b.path : x < y
        }
    }

    private static func score(_ u: URL, _ want: String, _ base: Int) -> Int {
        let k = key(u.lastPathComponent)
        return (k == want ? 0 : k.hasPrefix(want) ? 100 : 200) + min(u.pathComponents.count - base, 99)
    }

    /// Project folders under the usual code folders, three levels deep, not looking inside a project. The latest changed come first.
    static func projects(home: URL, fm: FileManager = .default) -> [URL] {
        var out: [URL] = [], seen: Set<String> = []
        func visit(_ dir: URL, depth: Int) {
            let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            for name in names.sorted() where !name.hasPrefix(".") && !noise.contains(name.lowercased()) {
                let u = dir.appending(path: name, directoryHint: .isDirectory)
                let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey])
                guard v?.isDirectory == true, v?.isSymbolicLink != true, v?.isPackage != true,
                      seen.insert(u.path.lowercased()).inserted, out.count < 200 else { continue }
                let inside = (try? fm.contentsOfDirectory(atPath: u.path)) ?? []
                if inside.contains(where: { markers.contains($0) || parts.contains($0.lowercased()) || $0.hasSuffix(".xcodeproj") }) || dir.lastPathComponent.lowercased() == "projects" {
                    out.append(u)
                } else if depth < 3 {
                    visit(u, depth: depth + 1)
                }
            }
        }
        var visited: Set<String> = []
        for r in roots where visited.insert(r.lowercased()).inserted { visit(home.appending(path: r, directoryHint: .isDirectory), depth: 1) }
        func changed(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        return out.map { ($0, changed($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
    }
}
