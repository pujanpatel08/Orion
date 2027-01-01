import Foundation

/// What kind of thing a file is, for deciding whether Orion may open it without asking.
nonisolated enum FileKind: Equatable, Sendable {
    /// A document or media type on the allowlist: opens without asking when the owner named it.
    case allowed
    /// A folder: opened by showing it in Finder.
    case folder
    /// Anything else: always asks.
    case other
    /// Programs, installers, scripts and internet shortcuts: never.
    case blocked
}

nonisolated struct FileFacts: Equatable, Sendable {
    var resolvedPath: String?
    var isExecutable: Bool
    var kind: FileKind = .allowed
}

/// The app's own copy of the brain's policy (brain/src/orion_brain/tools/policy.py). The cases
/// in policy_cases.json run against both. The app may only raise a tier, never lower one.
nonisolated enum ActionPolicy {
    // MARK: - Public

    static func decide(tool: String, args: JSONValue, ownerText: String, tainted: Bool, now: Date,
                       fileInfo: (String) -> FileFacts = realFileInfo) -> (ActionTier, String) {
        guard let spec = specs[tool] else { return (.never, "invalid") }
        guard Validator.validate(tool: tool, args: args, now: now) else { return (.never, "invalid") }
        if neverReason(tool, args, fileInfo: fileInfo) != nil { return (.never, "never") }
        if !hasSideEffect(tool: tool, args: args) { return (.auto, "ok") }
        // A message or a call: always asks, whoever worded it.
        if spec.asks { return (.confirm, tool.hasPrefix("app_") || tool.hasPrefix("ui_") ? "changes_app" : "leaves_mac") }
        if tainted { return (.confirm, "tainted") }
        // A file type off the allowlist always asks, even when the owner named the file.
        if tool == "open_file", let p = args["path"]?.string, fileInfo(normpath(expanduser(p))).kind == .other {
            return (.confirm, "file_type")
        }
        // "Close Notes" must not close whatever tab is in front: with no site, the owner has to say "tab".
        if tool == "close_tab", (args["site"]?.string ?? "").isEmpty, !words(ownerText).contains("tab") { return (.confirm, "not_named") }
        // "Good night" turns the screen off, and nothing else.
        if tool == "run_shortcut", namesProgram(ownerText + " " + (args["name"]?.string ?? "")) { return (.confirm, "not_named") }
        if tool == "mac_control", args["action"]?.string == "sleep_display", !Set(words(ownerText)).isDisjoint(with: ["night", "goodnight", "bed", "sleep"]) {
            return (.auto, "named")
        }
        if named(spec, args, ownerText) { return (.auto, "named") }
        return (.confirm, "not_named")
    }

    /// Whether this call changes something or sends something out. An unknown tool counts as if it did.
    static func hasSideEffect(tool: String, args: JSONValue) -> Bool {
        // The top headlines and the weather here send nothing the owner or the model wrote.
        let asksNothing = (tool == "look_up" && (args["query"]?.string ?? "").isEmpty) || (tool == "weather" && (args["place"]?.string ?? "").isEmpty)
        return (specs[tool]?.sideEffect ?? true) && !asksNothing && !(tool == "media" && args["action"]?.string == "now_playing")
    }

    /// Whether the request must be in the audit log before it runs. Scrolling needs no card, but it still works another app.
    static func needsRecord(tool: String, args: JSONValue) -> Bool { tool == "ui_scroll" || hasSideEffect(tool: tool, args: args) }

    /// "Open my garden project" has to search first, and a search counts as outside text. Showing a folder in
    /// Finder runs nothing, so one whose whole name the owner said needs no card after that search. Files still do.
    static func isNamedFolder(tool: String, args: JSONValue, ownerText: String, fileInfo: (String) -> FileFacts) -> Bool {
        guard tool == "open_file", let spec = specs[tool], let p = args["path"]?.string else { return false }
        return fileInfo(normpath(expanduser(p))).kind == .folder && named(spec, args, ownerText)
    }

    /// A word like setup.pkg or install.sh: "run setup.pkg" means a file, not a Shortcut.
    private static func namesProgram(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).contains {
            execSuffixes.contains(suffix($0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’()[],;:!?."))).lowercased())
        }
    }

    static func effective(brain: ActionRequest, app: ActionTier) -> ActionTier { max(brain.tier, app) }

    /// Tools whose non-empty results taint the session.
    static func taints(tool: String, args: JSONValue) -> Bool {
        if tool == "media" { return args["action"]?.string == "now_playing" }
        // Only a rule reads menus, to find the one command the owner named; the card shows it.
        if tool == "app_items", args["kind"]?.string == "menu item" { return false }
        return specs[tool]?.taints ?? false
    }

    static func realFileInfo(_ path: String) -> FileFacts {
        let url = URL(filePath: path)
        let resolved = url.resolvingSymlinksInPath().path
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: resolved, isDirectory: &isDir)
        let exec = exists && (isDir.boolValue
            ? resolved.lowercased().hasSuffix(".app") || Bundle(path: resolved)?.executableURL != nil
            : FileManager.default.isExecutableFile(atPath: resolved))
        let kind: FileKind = exists ? FileTypes.kind(of: URL(filePath: resolved), isDirectory: isDir.boolValue) : .allowed
        return FileFacts(resolvedPath: resolved, isExecutable: exec, kind: kind)
    }

    // MARK: - Table

    struct Spec {
        let sideEffect: Bool
        let taints: Bool
        let named: [String]
        let verbs: [String]
        var asks = false
    }

    static let specs: [String: Spec] = [
        "open_app": Spec(sideEffect: true, taints: false, named: ["name"], verbs: ["open", "launch", "start", "switch", "go", "pull", "bring", "restore", "unminimize"]),
        "quit_app": Spec(sideEffect: true, taints: false, named: ["name"], verbs: ["quit", "close", "exit"]),
        "open_url": Spec(sideEffect: true, taints: false, named: ["url"],
                         verbs: ["open", "go", "visit", "show", "pull", "launch", "load"]),
        "close_tab": Spec(sideEffect: true, taints: false, named: ["site"], verbs: ["close", "shut", "rid"]),
        "find_files": Spec(sideEffect: false, taints: true, named: [], verbs: []),
        "open_file": Spec(sideEffect: true, taints: false, named: ["path"], verbs: ["open", "show", "launch", "pull", "load", "go", "bring"]),
        "reveal_file": Spec(sideEffect: true, taints: false, named: ["path"], verbs: ["reveal", "show", "find", "open"]),
        "set_volume": Spec(sideEffect: true, taints: false, named: [],
                           verbs: ["volume", "louder", "quieter", "mute", "unmute", "up", "down", "turn", "lower", "raise", "loud", "quiet"]),
        "media": Spec(sideEffect: true, taints: false, named: [],
                      verbs: ["play", "pause", "next", "skip", "previous", "resume", "unpause", "put"]),
        "set_timer": Spec(sideEffect: true, taints: false, named: [], verbs: ["timer", "countdown"]),
        "list_timers": Spec(sideEffect: false, taints: false, named: [], verbs: []),
        "cancel_timer": Spec(sideEffect: true, taints: false, named: [], verbs: ["cancel", "stop", "clear", "kill", "delete"]),
        "repeat_reminder": Spec(sideEffect: true, taints: false, named: ["text"], verbs: ["remind", "reminder"]),
        "list_repeating": Spec(sideEffect: false, taints: false, named: [], verbs: []),
        "stop_repeating": Spec(sideEffect: true, taints: false, named: [], verbs: ["stop", "quit", "cancel", "delete", "remove", "turn", "clear"]),
        "schedule_command": Spec(sideEffect: true, taints: false, named: ["command"], verbs: []),
        "list_scheduled": Spec(sideEffect: false, taints: false, named: [], verbs: []),
        "cancel_scheduled": Spec(sideEffect: true, taints: false, named: [], verbs: ["cancel", "stop", "delete", "remove", "turn", "clear"]),
        "save_routine": Spec(sideEffect: true, taints: false, named: ["name", "command"], verbs: []),
        "list_routines": Spec(sideEffect: false, taints: false, named: [], verbs: []),
        "delete_routine": Spec(sideEffect: true, taints: false, named: [], verbs: ["delete", "remove", "forget", "cancel"]),
        "app_items": Spec(sideEffect: false, taints: true, named: [], verbs: []),
        "app_read": Spec(sideEffect: false, taints: true, named: [], verbs: []),
        "ui_items": Spec(sideEffect: false, taints: true, named: [], verbs: []),
        "ui_scroll": Spec(sideEffect: false, taints: false, named: [], verbs: []),
        "ui_click": Spec(sideEffect: true, taints: false, named: [], verbs: [], asks: true),
        "ui_type": Spec(sideEffect: true, taints: false, named: [], verbs: [], asks: true),
        "app_object": Spec(sideEffect: true, taints: false, named: [], verbs: [], asks: true),
        "app_menu": Spec(sideEffect: true, taints: false, named: [], verbs: [], asks: true),
        "clipboard_read": Spec(sideEffect: false, taints: true, named: [], verbs: []),
        "clipboard_write": Spec(sideEffect: true, taints: false, named: [], verbs: ["copy", "clipboard"]),
        "list_reminders": Spec(sideEffect: false, taints: true, named: [], verbs: []),
        "create_reminder": Spec(sideEffect: true, taints: false, named: ["title"],
                                verbs: ["remind", "reminder", "add", "create", "put", "set"]),
        "list_events": Spec(sideEffect: false, taints: true, named: [], verbs: []),
        "create_event": Spec(sideEffect: true, taints: false, named: ["title"],
                             verbs: ["add", "create", "schedule", "put", "book", "event", "meeting", "calendar"]),
        "window": Spec(sideEffect: true, taints: false, named: ["app"],
                       verbs: ["minimize", "minimise", "hide", "maximize", "maximise", "fullscreen", "full", "left", "right", "center", "clear", "desktop", "side", "next", "way"]),
        "web_search": Spec(sideEffect: true, taints: false, named: [],
                           verbs: ["search", "find", "look", "google", "youtube", "play", "watch", "show", "pull", "put", "video",
                                   "direction", "navigate", "take", "get", "map"]),
        "look_up": Spec(sideEffect: true, taints: true, named: [], verbs: []),
        "weather": Spec(sideEffect: true, taints: false, named: [], verbs: []),
        "mac_status": Spec(sideEffect: false, taints: false, named: [], verbs: []),
        "mac_control": Spec(sideEffect: true, taints: false, named: [],
                            verbs: ["lock", "sleep", "dark", "mode", "screenshot", "brightness", "brighter", "dimmer", "dim", "screen", "display", "bright"]),
        "run_shortcut": Spec(sideEffect: true, taints: false, named: ["name"], verbs: ["run", "start", "shortcut", "trigger", "activate", "scene", "light"]),
        "create_note": Spec(sideEffect: true, taints: false, named: ["text"], verbs: ["note", "write", "jot"]),
        "read_screen": Spec(sideEffect: false, taints: true, named: [], verbs: []),
        "find_contact": Spec(sideEffect: false, taints: true, named: [], verbs: []),
        "send_message": Spec(sideEffect: true, taints: false, named: [], verbs: [], asks: true),
        "send_email": Spec(sideEffect: true, taints: false, named: [], verbs: [], asks: true),
        "find_mail": Spec(sideEffect: false, taints: true, named: [], verbs: []),
        "reply_email": Spec(sideEffect: true, taints: false, named: [], verbs: [], asks: true),
        "list_mail": Spec(sideEffect: false, taints: true, named: [], verbs: []),
        "start_call": Spec(sideEffect: true, taints: false, named: [], verbs: [], asks: true),
        "show_dashboard": Spec(sideEffect: false, taints: false, named: [], verbs: []),
        "undo_last": Spec(sideEffect: true, taints: false, named: [], verbs: ["undo"]),
    ]

    static let execSuffixes: Set<String> = [".app", ".command", ".sh", ".tool", ".pkg", ".dmg", ".workflow", ".scpt",
                                            ".terminal", ".webloc", ".jar", ".py", ".fileloc", ".inetloc", ".mpkg",
                                            ".mobileconfig", ".prefpane",
                                            ".ftploc", ".afploc", ".mailloc", ".vncloc", ".url"]
    static let protectedApps: Set<String> = ["orion", "finder", "loginwindow", "dock", "systemuiserver", "system ui server"]
    /// Secrets, security settings and Orion itself: never read or worked through their menus.
    static let privateApps: Set<String> = ["passwords", "keychain access", "1password", "bitwarden", "lastpass", "dashlane", "keepassxc", "system settings", "system preferences", "orion"]
    static let privateBundles = ["com.apple.passwords", "com.apple.keychainaccess", "com.apple.systempreferences", "com.1password", "com.agilebits",
                                 "com.bitwarden", "com.lastpass", "com.dashlane", "org.keepassxc", "dev.pujanpatel08.orion"]

    static func isPrivateApp(_ name: String) -> Bool {
        var n = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if n.hasSuffix(".app") { n = String(n.dropLast(4)) }
        return privateApps.contains(n) || n.hasPrefix("1password")
    }

    /// Sending has its own tool, whose card shows who gets what.
    static func isBlockedMenu(_ path: String) -> Bool {
        guard let last = path.components(separatedBy: " > ").last else { return true }
        return words(last).first == "send"
    }

    // Money, sending and permissions stay with the owner, whatever the button is in.
    static let blockedClicks: Set<String> = ["send", "buy", "pay", "payment", "purchase", "checkout", "donate", "subscribe", "transfer", "withdraw", "trade", "sell", "bid",
                                             "allow", "authorize", "authorise", "grant", "approve"]
    static let orderWords: Set<String> = ["place", "now", "confirm", "submit", "complete", "my", "your"]
    static let blockedFields: Set<String> = ["password", "passcode", "passphrase", "pin", "cvv", "cvc", "ssn", "iban", "passport", "otp"]
    static let blockedFieldPairs = [["card", "number"], ["security", "code"], ["social", "security"], ["routing", "number"], ["account", "number"], ["verification", "code"], ["credit", "card"], ["debit", "card"], ["api", "key"]]
    static let terminals: Set<String> = ["terminal", "iterm", "iterm2", "ghostty", "warp", "kitty", "alacritty", "wezterm", "hyper", "tabby", "script editor"]
    static let terminalBundles = ["com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp", "net.kovidgoyal.kitty", "org.alacritty",
                                  "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby", "com.apple.scripteditor2"]

    static func isBlockedClick(_ name: String) -> Bool {
        if isDisguised(name) { return true }
        let w = words(name), all = spelled(name)
        if !all.isDisjoint(with: blockedClicks) || zip(w, w.dropFirst()).contains(where: { $0 == "check" && $1 == "out" }) { return true }
        if all.contains("order"), w.joined() == "order" || !all.isDisjoint(with: orderWords) { return true }
        return hasPrice(name)
    }

    /// The words, and what any words in a row spell together: "B U Y now" says buy.
    static func spelled(_ name: String) -> Set<String> {
        let raw = rawWords(name)
        var out = Set(raw.map(fold))
        for i in raw.indices {
            var run = raw[i]
            for next in raw[(i + 1)...].prefix(23) {
                run += next
                if run.unicodeScalars.count > 24 { break }
                out.insert(fold(run))
            }
        }
        return out
    }

    /// A price on a button is a purchase, in any currency: "$5", "4,99 €", "USD 5".
    static func hasPrice(_ name: String) -> Bool {
        func plain(_ s: String) -> String { String(String.UnicodeScalarView(s.unicodeScalars.map { $0.properties.generalCategory == .currencySymbol ? "$" : $0 })) }
        let s = plain(normalize(plain(name))).lowercased(), codes = "usd|eur|gbp|inr|rs|cad|aud|nzd|jpy|cny|chf|sek|nok|dkk|sgd|hkd|krw|brl|mxn|zar|aed|btc|eth|usdt|usdc"
        return s.range(of: "(\\$|\\b(\(codes)))\\.?\\s*\\d|\\d\\s*(\\$|(\(codes))\\b)", options: .regularExpression) != nil
    }

    static func isBlockedField(_ name: String) -> Bool {
        isDisguised(name) || !spelled(name).isDisjoint(with: blockedFields.union(blockedFieldPairs.map { $0.joined() }))
    }

    /// Hidden characters, or Latin letters mixed with Greek or Cyrillic ones that look the same.
    static func isDisguised(_ name: String) -> Bool {
        let u = name.unicodeScalars
        if u.contains(where: { $0.properties.generalCategory == .format || $0.properties.generalCategory == .control }) { return true }
        return u.contains { $0.isASCII && $0.properties.isAlphabetic } && u.contains { (0x370...0x52F).contains($0.value) }
    }

    static func hasControls(_ text: String) -> Bool {
        text.unicodeScalars.contains { [.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }
    }

    static func isTerminal(_ name: String, _ bundleID: String? = nil) -> Bool {
        var n = normalize(name).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if n.hasSuffix(".app") { n = String(n.dropLast(4)) }
        return terminals.contains(n) || terminalBundles.contains { bundleID?.lowercased().hasPrefix($0) == true }
    }

    static let stopwords: Set<String> = ["a", "an", "the", "to", "me", "my", "for", "of", "on", "at", "in", "and", "please",
                                         "can", "you", "could", "would", "i", "it", "that", "this", "some", "up", "app"]

    // MARK: - Never

    private static func neverReason(_ tool: String, _ args: JSONValue, fileInfo: (String) -> FileFacts) -> String? {
        switch tool {
        case "open_url":
            let scheme = URLBits.parse((args["url"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)).scheme
            if scheme != "http" && scheme != "https" { return "url scheme not allowed" }
        case "open_file", "reveal_file":
            let path = args["path"]?.string ?? ""
            if !underHome(path) { return "path outside the home folder" }
            return blockedReason(tool: tool, path: path, facts: fileInfo(normpath(expanduser(path))))
        case "quit_app":
            var n = normalize(args["name"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if n.hasSuffix(".app") { n = String(n.dropLast(4)) }
            if protectedApps.contains(n) { return "protected app" }
        case "app_items", "app_read", "app_object", "app_menu":
            if isPrivateApp(args["app"]?.string ?? "") { return "private app" }
            if tool == "app_menu", isBlockedMenu(args["item"]?.string ?? "") { return "sending has its own tool" }
        case "ui_items", "ui_click", "ui_type", "ui_scroll":
            if isPrivateApp(args["app"]?.string ?? "") { return "private app" }
            let name = args["name"]?.string ?? ""
            if tool == "ui_click", isBlockedClick(name) { return "a button for the owner" }
            if tool == "ui_type" {
                if isBlockedField(name) { return "a private field" }
                if isTerminal(args["app"]?.string ?? "") { return "terminal" }
                if hasControls(args["text"]?.string ?? "") { return "control character" }
            }
        default: break
        }
        return nil
    }

    /// Why a file may not be opened or revealed, given what the file system says about it. The
    /// runners call this too, with the same facts they then open the resolved path from.
    static func blockedReason(tool: String, path: String, facts: FileFacts) -> String? {
        if !underHome(path) { return "path outside the home folder" }
        let expanded = normpath(expanduser(path))
        if tool == "open_file" {
            let parts = expanded.split(separator: "/").map(String.init)
            if parts.contains(where: { execSuffixes.contains(suffix($0)) }) { return "executable file" }
        }
        if let resolved = facts.resolvedPath {
            let r = normpath(expanduser(resolved))
            if r != expanded && !(underHome(r) || underResolvedHome(r)) { return "path outside the home folder" }
        }
        if tool == "open_file" {
            // What a symlink points at counts too: notes.txt that resolves to x.app is an app.
            if let resolved = facts.resolvedPath {
                let rparts = normpath(expanduser(resolved)).split(separator: "/").map(String.init)
                if rparts.contains(where: { execSuffixes.contains(suffix($0)) }) { return "executable file" }
            }
            if facts.isExecutable || facts.kind == .blocked { return "executable file" }
        }
        return nil
    }

    // MARK: - Named

    private static func named(_ spec: Spec, _ args: JSONValue, _ ownerText: String) -> Bool {
        let owner = Set(words(ownerText))
        if !spec.verbs.isEmpty && !spec.verbs.contains(where: { owner.contains(fold($0)) }) { return false }
        for field in spec.named {
            guard var value = args[field]?.string, !value.isEmpty else { continue }
            if field == "url" {
                let host = URLBits.parse(value.trimmingCharacters(in: .whitespacesAndNewlines)).host ?? ""
                if !urlNamed(host: host, ownerText: ownerText) { return false }
                continue
            }
            if field == "path" { value = stem(of: value) }
            let need = words(value).filter { !stopwords.contains($0) }
            if need.isEmpty || !need.allSatisfy({ owner.contains($0) }) { return false }
        }
        return true
    }

    // Hosting suffixes (github.io and friends) host other people's sites, so a bare word never names one.
    private static let suffixes = ["co.uk", "com", "org", "net", "io", "dev", "app", "edu", "gov"]
    private static let hostingSuffixes = ["github.io", "netlify.app", "vercel.app", "pages.dev", "herokuapp.com", "web.app"]

    private static func stripWWW(_ h: String) -> String { h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }

    /// Host-like words: letters, digits and hyphens joined by dots, at least one dot (ASCII, like the brain).
    private static func hostTokens(_ text: String) -> (tokens: [String], rest: String) {
        func isHostChar(_ u: Unicode.Scalar) -> Bool {
            (u.value >= 97 && u.value <= 122) || (u.value >= 48 && u.value <= 57) || u == "-"
        }
        let scalars = Array(text.unicodeScalars)
        var tokens: [String] = []
        var rest = String.UnicodeScalarView()
        var i = 0
        while i < scalars.count {
            guard isHostChar(scalars[i]) else { rest.append(scalars[i]); i += 1; continue }
            // Greedy match like [a-z0-9-]+(?:\.[a-z0-9-]+)+ : take label, then as many .label as follow.
            var j = i
            while j < scalars.count, isHostChar(scalars[j]) { j += 1 }
            var end = j
            var dots = 0
            while end < scalars.count, scalars[end] == ".", end + 1 < scalars.count, isHostChar(scalars[end + 1]) {
                var k = end + 1
                while k < scalars.count, isHostChar(scalars[k]) { k += 1 }
                end = k; dots += 1
            }
            if dots > 0 {
                tokens.append(String(String.UnicodeScalarView(scalars[i..<end])))
                rest.append(" ")
                i = end
            } else {
                for u in scalars[i..<j] { rest.append(u) }
                i = j
            }
        }
        return (tokens, String(rest))
    }

    private static func mainLabel(_ host: String) -> String? {
        if hostingSuffixes.contains(where: { host.hasSuffix("." + $0) }) { return nil }
        for suffix in suffixes.sorted(by: { $0.count > $1.count }) where host.hasSuffix("." + suffix) {
            // Exactly one label left of the suffix: docs.github.com is not "github".
            let rest = String(host.dropLast(suffix.count + 1))
            return rest.isEmpty || rest.contains(".") ? nil : rest
        }
        return nil
    }

    /// A host-like word in the owner's text must be the host or a dot-bounded parent domain of it; a
    /// bare word counts only when it is the registrable domain's main label.
    static func urlNamed(host rawHost: String, ownerText: String) -> Bool {
        let host = stripWWW(rawHost.lowercased())
        if host.isEmpty { return false }
        let (tokens, rest) = hostTokens(normalize(ownerText).lowercased())
        if tokens.map(stripWWW).contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        guard let label = mainLabel(host) else { return false }
        return Set(words(rest)).contains(fold(label))
    }

    // MARK: - Text helpers (ports of persona.checks.normalize and the brain's word folding)

    static func normalize(_ text: String) -> String {
        var s = text.precomposedStringWithCompatibilityMapping
        for (a, b) in [("\u{2018}", "'"), ("\u{2019}", "'"), ("\u{201C}", "\""), ("\u{201D}", "\"")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        var out = ""
        var inSpace = false
        for ch in s {
            if ch.isWhitespace {
                if !inSpace { out.append(" ") }
                inSpace = true
            } else {
                out.append(ch); inSpace = false
            }
        }
        return out
    }

    static func fold(_ w: String) -> String {
        w.unicodeScalars.count > 3 && w.hasSuffix("s") && !w.hasSuffix("ss") ? String(w.dropLast()) : w
    }

    /// Unicode letters and digits (Python's `[^\W_]`).
    private static func isWordScalar(_ u: Unicode.Scalar) -> Bool {
        switch u.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    static func words(_ text: String) -> [String] { rawWords(text).map(fold) }

    private static func rawWords(_ text: String) -> [String] {
        let s = normalize(text).lowercased().replacingOccurrences(of: "'s", with: "").replacingOccurrences(of: "'", with: "")
        var out: [String] = []
        var cur = ""
        for u in s.unicodeScalars {
            if isWordScalar(u) {
                cur.unicodeScalars.append(u)
            } else if !cur.isEmpty {
                out.append(cur); cur = ""
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    // MARK: - Paths (posixpath semantics)

    static var home: String { normpath(FileManager.default.homeDirectoryForCurrentUser.path) }
    static var resolvedHome: String { normpath(URL(filePath: home).resolvingSymlinksInPath().path) }

    static func expanduser(_ p: String) -> String {
        if p == "~" { return home }
        if p.hasPrefix("~/") { return home + String(p.dropFirst(1)) }
        return p
    }

    static func normpath(_ p: String) -> String {
        if p.isEmpty { return "." }
        var initial = p.hasPrefix("/") ? 1 : 0
        if p.hasPrefix("//") && !p.hasPrefix("///") { initial = 2 }
        var out: [String] = []
        for comp in p.split(separator: "/", omittingEmptySubsequences: true).map(String.init) {
            if comp == "." { continue }
            if comp != ".." || (initial == 0 && out.isEmpty) || (out.last == "..") { out.append(comp) }
            else if !out.isEmpty { out.removeLast() }
        }
        let r = String(repeating: "/", count: initial) + out.joined(separator: "/")
        return r.isEmpty ? "." : r
    }

    static func underHome(_ p: String) -> Bool { under(p, home) }
    static func underResolvedHome(_ p: String) -> Bool { under(p, resolvedHome) }

    private static func under(_ p: String, _ h: String) -> Bool {
        let n = normpath(expanduser(p))
        return n.hasPrefix("/") && (n == h || n.hasPrefix(h + "/"))
    }

    /// pathlib's `.suffix` of a single path component.
    static func suffix(_ name: String) -> String {
        guard let i = name.lastIndex(of: "."), i != name.startIndex, name.index(after: i) != name.endIndex else { return "" }
        return String(name[i...]).lowercased()
    }

    /// pathlib's `PurePosixPath(p).stem`.
    static func stem(of p: String) -> String {
        guard let name = p.split(separator: "/").last.map(String.init) else { return "" }
        guard let i = name.lastIndex(of: "."), i != name.startIndex, name.index(after: i) != name.endIndex else { return name }
        return String(name[..<i])
    }
}

/// Just enough of urllib.parse.urlparse: the scheme and the host name.
nonisolated enum URLBits {
    static func parse(_ raw: String) -> (scheme: String, host: String?) {
        let url = raw.filter { $0 != "\t" && $0 != "\r" && $0 != "\n" }
        var scheme = ""
        var rest = Substring(url)
        if let i = url.firstIndex(of: ":"), i != url.startIndex, url[url.startIndex].isASCII, url[url.startIndex].isLetter,
           url[..<i].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) {
            scheme = url[..<i].lowercased()
            rest = url[url.index(after: i)...]
        }
        guard rest.hasPrefix("//") else { return (scheme, nil) }
        let afterSlashes = rest.dropFirst(2)
        let netloc = afterSlashes.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        var hostPart = netloc.split(separator: "@", omittingEmptySubsequences: false).last.map(Substring.init) ?? netloc
        if hostPart.hasPrefix("[") {
            hostPart = hostPart.dropFirst().prefix { $0 != "]" }
        } else {
            hostPart = hostPart.prefix { $0 != ":" }
        }
        let host = hostPart.lowercased()
        return (scheme, host.isEmpty ? nil : host)
    }
}

/// Argument checks matching the brain's pydantic models (extra keys forbidden).
nonisolated enum Validator {
    private enum Kind {
        case str(Int, Int)
        case int(Int, Int)
        case bool
        case oneOf([String])
        case date
        case rule
    }

    private static let schemas: [String: (required: [String: Kind], optional: [String: Kind])] = [
        "open_app": (["name": .str(1, 60)], [:]),
        "quit_app": (["name": .str(1, 60)], [:]),
        "open_url": (["url": .str(1, 2000)], [:]),
        "close_tab": ([:], ["site": .str(0, 60), "browser": .oneOf(["chrome", "safari"])]),
        "find_files": ([:],
                       ["query": .str(0, 200), "kind": .oneOf(["any", "pdf", "image", "document", "folder", "project", "app"]), "modified_within_days": .int(1, 3650)]),
        "open_file": (["path": .str(1, 1024)], [:]),
        "reveal_file": (["path": .str(1, 1024)], [:]),
        "set_volume": ([:], ["level": .int(0, 100), "mute": .bool, "delta": .int(-100, 100)]),
        "media": (["action": .oneOf(["play", "pause", "next", "previous", "now_playing"])], [:]),
        "set_timer": (["seconds": .int(1, 86400)], ["label": .str(0, 60)]),
        "list_timers": ([:], [:]),
        "cancel_timer": ([:], ["id": .str(0, 64)]),
        "repeat_reminder": (["text": .str(1, 120), "minutes": .int(5, 1440)],
                            ["start": .int(0, 1439), "end": .int(0, 1439), "weekdays": .bool, "for_minutes": .int(5, 1440)]),
        "list_repeating": ([:], [:]),
        "schedule_command": (["command": .str(1, 300), "at": .date], ["repeat": .rule]),
        "list_scheduled": ([:], [:]),
        "cancel_scheduled": (["id": .str(1, 64)], [:]),
        "save_routine": (["name": .str(1, 60), "command": .str(1, 300)], [:]),
        "list_routines": ([:], [:]),
        "delete_routine": (["id": .str(1, 64)], [:]),
        "app_items": (["kind": .str(1, 40)], ["app": .str(0, 60)]),
        "app_read": (["app": .str(1, 60), "kind": .str(1, 40), "name": .str(1, 200)], [:]),
        "ui_items": (["kind": .oneOf(["button", "field"])], ["app": .str(0, 60)]),
        "ui_scroll": (["direction": .oneOf(["up", "down", "top", "bottom"])], ["app": .str(0, 60)]),
        "ui_click": (["app": .str(1, 60), "window": .str(0, 200), "kind": .oneOf(["button", "link", "checkbox", "option", "tab", "menu"]), "name": .str(1, 150)], [:]),
        "ui_type": (["app": .str(1, 60), "window": .str(0, 200), "name": .str(1, 150), "text": .str(1, 2000)], [:]),
        "app_object": (["app": .str(1, 60), "command": .oneOf(["show", "play", "duplicate", "delete"]), "kind": .str(1, 40), "name": .str(1, 200)], [:]),
        "app_menu": (["app": .str(1, 60), "item": .str(1, 300)], [:]),
        "stop_repeating": (["id": .str(1, 64)], [:]),
        "clipboard_read": ([:], [:]),
        "clipboard_write": (["text": .str(0, 10000)], [:]),
        "list_reminders": ([:], ["list": .str(0, 100), "due_before": .date]),
        "create_reminder": (["title": .str(1, 200)], ["due": .date, "list": .str(0, 100), "repeat": .rule]),
        "list_events": (["start": .date, "end": .date], [:]),
        "create_event": (["title": .str(1, 200), "start": .date],
                         ["end": .date, "duration_minutes": .int(5, 1440), "calendar": .str(0, 100), "location": .str(0, 200), "repeat": .rule]),
        "window": (["action": .oneOf(["minimize", "minimize_all", "hide", "maximize", "fullscreen", "left", "right", "center"])], ["app": .str(0, 60)]),
        "web_search": (["query": .str(1, 200)],
                       ["site": .oneOf(["google", "youtube", "maps", "directions", "spotify", "amazon", "wikipedia", "reddit", "github"]), "play": .bool]),
        "look_up": ([:], ["query": .str(0, 200)]),
        "weather": ([:], ["place": .str(0, 80)]),
        "mac_status": ([:], [:]),
        "mac_control": (["action": .oneOf(["lock_screen", "sleep_display", "sleep_mac", "dark_mode", "light_mode", "screenshot", "brightness"])],
                        ["level": .int(0, 100), "delta": .int(-100, 100)]),
        "run_shortcut": (["name": .str(1, 80)], [:]),
        "create_note": (["text": .str(1, 4000)], [:]),
        "read_screen": ([:], [:]),
        "find_contact": (["name": .str(1, 80)], [:]),
        "send_message": (["to": .str(1, 120), "handle": .str(3, 120), "text": .str(1, 2000)], [:]),
        "send_email": (["to": .str(1, 120), "handle": .str(3, 120), "subject": .str(1, 200), "text": .str(1, 4000)], [:]),
        "find_mail": (["name": .str(0, 120)], [:]),
        "reply_email": (["to": .str(1, 120), "handle": .str(3, 120), "id": .str(1, 20), "subject": .str(0, 200), "text": .str(1, 4000)], [:]),
        "list_mail": ([:], [:]),
        "start_call": (["to": .str(1, 120), "handle": .str(3, 120)], ["video": .bool]),
        "show_dashboard": ([:], [:]),
        "undo_last": ([:], [:]),
    ]

    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    static func validate(tool: String, args: JSONValue, now: Date) -> Bool {
        guard let schema = schemas[tool], case .object(let o) = args else { return false }
        let allowed = Set(schema.required.keys).union(schema.optional.keys)
        guard Set(o.keys).isSubset(of: allowed) else { return false }
        var dates: [String: Date] = [:]
        func check(_ key: String, _ kind: Kind, _ v: JSONValue) -> Bool {
            switch (kind, v) {
            case (.str(let lo, let hi), .string(let s)): return (lo...hi).contains(s.unicodeScalars.count)
            case (.int(let lo, let hi), .number(let n)): return n == n.rounded() && n >= Double(lo) && n <= Double(hi)
            case (.bool, .bool): return true
            case (.oneOf(let opts), .string(let s)): return opts.contains(s)
            case (.rule, .string(let s)): return Repeat(s) != nil
            case (.date, .string(let s)):
                guard let d = parseDate(s) else { return false }
                dates[key] = d
                return true
            default: return false
            }
        }
        for (k, kind) in schema.required {
            guard let v = o[k], v != .null, check(k, kind, v) else { return false }
        }
        for (k, kind) in schema.optional {
            if let v = o[k], v != .null, !check(k, kind, v) { return false }
        }
        func present(_ k: String) -> Bool { (o[k].map { $0 != .null }) ?? false }
        let day: TimeInterval = 86400
        func inWindow(_ d: Date?) -> Bool { d == nil || (now.addingTimeInterval(-day) <= d! && d! <= now.addingTimeInterval(730 * day)) }
        switch tool {
        case "set_volume":
            return ["level", "mute", "delta"].filter(present).count == 1
        case "mac_control":
            return ["level", "delta"].filter(present).count == (o["action"]?.string == "brightness" ? 1 : 0)
        case "create_reminder":
            return inWindow(dates["due"]) && (!present("repeat") || dates["due"] != nil)
        case "schedule_command":
            return inWindow(dates["at"])
        case "list_events":
            guard let s = dates["start"], let e = dates["end"] else { return false }
            return e > s && e.timeIntervalSince(s) <= 31 * day
        case "create_event":
            guard let s = dates["start"] else { return false }
            if let e = dates["end"], e <= s { return false }
            return inWindow(s) && inWindow(dates["end"])
        default: return true
        }
    }
}
