import Foundation

/// "Pause the music in 20 minutes" and "when I say movie time, close Slack". It keeps the owner's own words on disk
/// and hands them back to the chat as their message, so a command run later passes the same checks as one said now.
/// They run only while Orion does. One missed by up to an hour still runs; an older one is only mentioned.
final class SavedCommands: ActionRunner {
    struct Command: Codable, Equatable {
        let id: String
        let command: String
        /// The first time; every later one is counted from it, so the 31st stays the 31st.
        let first: Date
        var next: Date
        var rule: String?
    }

    struct Routine: Codable, Equatable {
        let id: String
        let name: String
        let command: String
    }

    struct Contents: Codable, Equatable {
        var commands: [Command] = []
        var routines: [Routine] = []
    }

    let tools: Set<String> = ["schedule_command", "list_scheduled", "cancel_scheduled", "save_routine", "list_routines", "delete_routine"]
    let undoKinds: Set<UndoRecord.Kind> = [.restoreSaved]
    static let limit = 40
    static let grace: TimeInterval = 3600

    private(set) var contents: Contents
    private let file: URL
    private let isBusy: () -> Bool
    private let now: () -> Date
    private let calendar: Calendar
    private let tell: (String) -> Void
    private let runCommand: (String) -> Void
    private var loop: Task<Void, Never>?

    init(file: URL, isBusy: @escaping () -> Bool = { false }, now: @escaping () -> Date = Date.init, calendar: Calendar = .current,
         tell: @escaping (String) -> Void, run: @escaping (String) -> Void) {
        self.file = file
        self.isBusy = isBusy
        self.now = now
        self.calendar = calendar
        self.tell = tell
        runCommand = run
        contents = (try? Self.decoder.decode(Contents.self, from: Data(contentsOf: file))) ?? Contents()
    }

    func start() {
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.check()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// Runs the oldest one due. The next waits for the next look, when Orion is done with this one.
    func check() {
        let t = now()
        guard let due = contents.commands.filter({ $0.next <= t }).min(by: { $0.next < $1.next }), !isBusy() else { return }
        var after = contents
        if let i = after.commands.firstIndex(of: due) {
            if let next = Self.next(due, after: t, calendar) { after.commands[i].next = next } else { after.commands.remove(at: i) }
        }
        // Saved before it runs: a command that can't be marked done would run again and again.
        guard (try? save(after)) != nil else { return }
        if t.timeIntervalSince(due.next) <= Self.grace {
            runCommand(due.command)
        } else {
            let when = due.next.formatted(.dateTime.weekday(.wide).hour().minute())
            tell("I missed this one while Orion or your Mac was off (\(when)): \(CardRows.escape(due.command)).")
        }
    }

    /// The first time after `t`, or nil when it was only for once.
    static func next(_ c: Command, after t: Date, _ cal: Calendar) -> Date? {
        guard let rule = c.rule.flatMap(Repeat.init) else { return nil }
        let (unit, step): (Calendar.Component, Int) = switch rule {
        case .daily, .on: (.day, 1)
        case .weekly: (.day, 7)
        case .biweekly: (.day, 14)
        case .monthly: (.month, 1)
        case .yearly: (.year, 1)
        }
        for n in 1...20_000 {
            guard let d = cal.date(byAdding: unit, value: n * step, to: c.first) else { return nil }
            if d <= t { continue }
            if case .on(let days) = rule, !days.contains(cal.component(.weekday, from: d)) { continue }
            return d
        }
        return nil
    }

    /// What a routine's name stands for: "movie time", "Hey Orion, movie time", "start my movie time routine".
    func command(for said: String) -> String? {
        let whole = Self.plain(said)
        guard !whole.isEmpty else { return nil }
        let short = Self.bare(whole)
        return contents.routines.first { Self.plain($0.name) == whole }?.command
            ?? contents.routines.first { Self.plain($0.name) == short }?.command
    }

    static func plain(_ s: String) -> String {
        var words = s.lowercased().replacing("’", with: "").replacing("'", with: "")
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        if let i = words.firstIndex(of: "orion"), i <= 1, words.count > i + 1 { words.removeFirst(i + 1) }
        if words.count > 1, words.last == "please" || words.last == "orion" { words.removeLast() }
        return words.joined(separator: " ")
    }

    private static func bare(_ s: String) -> String {
        var words = s.split(separator: " ").map(String.init)
        if words.count > 1, words.first == "please" { words.removeFirst() }
        if words.count > 1, ["run", "start", "do"].contains(words[0]) {
            words.removeFirst()
            if words.count > 1, ["my", "the"].contains(words[0]) { words.removeFirst() }
        }
        if words.count > 1, words.last == "routine" { words.removeLast() }
        return words.joined(separator: " ")
    }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        var new = contents
        switch req.tool {
        case "list_scheduled":
            return RunOutcome(result: .object(["commands": .array(contents.commands.sorted { $0.next < $1.next }.map {
                var o: [String: JSONValue] = ["id": .string($0.id), "command": .string($0.command), "at": .string($0.next.ISO8601Format())]
                if let r = $0.rule { o["repeat"] = .string(r) }
                return .object(o)
            })]), undo: nil)
        case "list_routines":
            return RunOutcome(result: .object(["routines": .array(contents.routines.map {
                .object(["id": .string($0.id), "name": .string($0.name), "command": .string($0.command)])
            })]), undo: nil)
        case "schedule_command":
            guard let command = req.args["command"]?.string, let at = req.args["at"]?.string.flatMap(Validator.parseDate), at > now() else { throw ActionFailure(message: "failed") }
            // Said twice, it still runs once.
            let rule = req.args["repeat"]?.string
            new.commands.removeAll { $0.command == command && $0.next == at && $0.rule == rule }
            guard new.commands.count < Self.limit else { throw ActionFailure(message: "too many saved") }
            new.commands.append(Command(id: Self.id(), command: command, first: at, next: at, rule: rule))
            return try change(to: new, summary: "The scheduled command \"\(command)\"")
        case "save_routine":
            guard let name = req.args["name"]?.string, let command = req.args["command"]?.string else { throw ActionFailure(message: "failed") }
            new.routines.removeAll { Self.plain($0.name) == Self.plain(name) }
            guard new.routines.count < Self.limit else { throw ActionFailure(message: "too many saved") }
            new.routines.append(Routine(id: Self.id(), name: name, command: command))
            return try change(to: new, summary: "The routine \(name)")
        case "cancel_scheduled":
            let id = req.args["id"]?.string
            new.commands.removeAll { $0.id == id }
            guard new != contents else { throw ActionFailure(message: "no such item") }
            return try change(to: new, summary: "The cancelled command")
        default:
            let id = req.args["id"]?.string
            new.routines.removeAll { $0.id == id }
            guard new != contents else { throw ActionFailure(message: "no such item") }
            return try change(to: new, summary: "The deleted routine")
        }
    }

    /// Puts back what was there before. A command whose time has passed since then does not come back to run late.
    func invert(_ record: UndoRecord) async throws {
        guard record.kind == .restoreSaved, let s = record.payload.string, var old = try? Self.decoder.decode(Contents.self, from: Data(s.utf8)) else {
            throw ActionFailure(message: "failed")
        }
        let t = now()
        old.commands = old.commands.compactMap { c in
            guard c.next <= t else { return c }
            var c = c
            guard let next = Self.next(c, after: t, calendar) else { return nil }
            c.next = next
            return c
        }
        try save(old)
    }

    private func change(to new: Contents, summary: String) throws -> RunOutcome {
        let before = String(decoding: try Self.encoder.encode(contents), as: UTF8.self)
        try save(new)
        return RunOutcome(result: .object([:]), undo: UndoRecord(id: UUID().uuidString, summary: summary, kind: .restoreSaved, payload: .string(before)))
    }

    private func save(_ new: Contents) throws {
        try Self.encoder.encode(new).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        contents = new
    }

    private static func id() -> String { String(UUID().uuidString.prefix(8)) }
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()
}
