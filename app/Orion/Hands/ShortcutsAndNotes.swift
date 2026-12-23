import Foundation

protocol ShortcutsApp: AnyObject {
    func names() async throws -> [String]
    func run(_ name: String) async throws -> Bool
}

/// The Shortcuts command-line tool. The name goes in as one argument, straight from Shortcuts' own list.
final class SystemShortcuts: ShortcutsApp {
    private let tool = "/usr/bin/shortcuts"
    func names() async throws -> [String] {
        try await ProcessRunner.run(tool, ["list"], timeout: 10).text.split(separator: "\n").map(String.init)
    }
    func run(_ name: String) async throws -> Bool { try await ProcessRunner.run(tool, ["run", name], timeout: 60).status == 0 }
}

/// run_shortcut: one of the owner's Shortcuts, which is also how Orion reaches lights, Focus and routines.
final class ShortcutActions: ActionRunner {
    let tools: Set<String> = ["run_shortcut"]
    private let shortcuts: any ShortcutsApp

    init(shortcuts: any ShortcutsApp) { self.shortcuts = shortcuts }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        let names = try await shortcuts.names().filter { !$0.hasPrefix("-") }  // would read as an option
        // A Shortcut can do anything, so only the very name the policy checked (and a card showed) may run: no near matches.
        let wanted = Self.key(req.args["name"]?.string ?? "")
        guard !wanted.isEmpty, let name = names.first(where: { Self.key($0) == wanted }) else { throw ActionFailure(message: "no such shortcut") }
        guard try await shortcuts.run(name) else { throw ActionFailure(message: "failed") }
        return RunOutcome(result: .object(["done": .bool(true)]), undo: nil)
    }
}

extension ShortcutActions {
    /// Ignores case and spacing only.
    nonisolated static func key(_ s: String) -> String { s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}

protocol NotesApp: AnyObject { func add(html: String) async throws }

final class SystemNotes: NotesApp {
    static let source = """
        on addnote(theText)
            tell application "Notes" to make new note with properties {body:theText}
        end addnote
        """
    func add(html: String) async throws {
        try await ScriptRunner.shared.run(Self.source, app: "Notes", handler: "addnote", parameters: [html])
    }
}

/// create_note: a new note in the Notes app's default folder. Never changes one that exists.
final class NoteActions: ActionRunner {
    let tools: Set<String> = ["create_note"]
    private let notes: any NotesApp

    init(notes: any NotesApp) { self.notes = notes }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        let text = (req.args["text"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ActionFailure(message: "failed") }
        try await notes.add(html: Self.html(text))
        return RunOutcome(result: .object(["done": .bool(true)]), undo: nil)
    }

    /// Notes reads a body as HTML, so the text is escaped and stays text.
    nonisolated static func html(_ text: String) -> String {
        let safe = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        return safe.split(separator: "\n", omittingEmptySubsequences: false).map { "<div>\($0.isEmpty ? "<br>" : String($0))</div>" }.joined()
    }
}
