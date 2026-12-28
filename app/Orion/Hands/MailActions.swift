import Foundation

nonisolated struct MailItem: Equatable, Sendable { let from: String; let subject: String }

/// One email from the inbox. `address` is where a reply to it goes, `sender` the address it came from.
nonisolated struct FoundMail: Equatable, Sendable { let id: String; let from: String; let address: String; let sender: String; let subject: String; let text: String }

nonisolated enum MailBox: Equatable, Sendable {
    case noAccount
    /// The unread ones among the newest messages, newest first.
    case unread([MailItem])
}

protocol MailApp: AnyObject {
    func unread() async throws -> MailBox
    func send(to address: String, subject: String, text: String) async throws
    /// The newest emails whose sender holds `name` (all when empty), newest first. Only the first has its text.
    func find(_ name: String) async throws -> [FoundMail]
    func reply(id: String, address: String, subject: String, text: String) async throws
}

/// Mail by fixed scripts. Addresses and text only ever go in as parameters.
final class SystemMail: MailApp {
    static let looked = 40
    /// Takes the two characters that part rows and fields out of other people's text, so an email can't add a row of its own.
    nonisolated static let clean = """
        on orionclean(theValue)
            set t to theValue as text
            repeat with c in {character id 30, character id 31}
                set AppleScript's text item delimiters to (c as text)
                set parts to text items of t
                set AppleScript's text item delimiters to ""
                set t to parts as text
            end repeat
            return t
        end orionclean

        """
    static let unreadSource = clean + """
        tell application "Mail"
            if (count of accounts) is 0 then return "none"
            set out to ""
            set n to count of messages of inbox
            if n > \(looked) then set n to \(looked)
            repeat with i from 1 to n
                set m to message i of inbox
                if read status of m is false then set out to out & (my orionclean(sender of m)) & (character id 31) & (my orionclean(subject of m)) & (character id 30)
            end repeat
            return out
        end tell
        """
    static let sendSource = """
        on sendmail(theAddress, theSubject, theText)
            tell application "Mail"
                if (count of accounts) is 0 then return "none"
                set m to make new outgoing message with properties {subject:theSubject, content:theText, visible:false}
                tell m to make new to recipient at end of to recipients with properties {address:theAddress}
                if (send m) then return "sent"
                return "failed"
            end tell
        end sendmail
        """
    static let searched = 200
    static let findSource = clean + """
        on findmail(theName)
            tell application "Mail"
                if (count of accounts) is 0 then return "none"
                set u to character id 31
                set out to ""
                set hits to 0
                set n to count of messages of inbox
                if n > \(searched) then set n to \(searched)
                if n is 0 then return ""
                set who to sender of messages 1 thru n of inbox
                repeat with i from 1 to n
                    if theName is "" or (item i of who) contains theName then
                        set m to message i of inbox
                        set back to ""
                        try
                            set back to my orionclean(reply to of m)
                        end try
                        set topic to ""
                        try
                            set topic to my orionclean(subject of m)
                        end try
                        set letter to ""
                        if hits is 0 then
                            try
                                set letter to my orionclean(content of m)
                            end try
                        end if
                        set out to out & (id of m) & u & (my orionclean(item i of who)) & u & back & u & topic & u & letter & (character id 30)
                        set hits to hits + 1
                        if hits is 8 or theName is "" then return out
                    end if
                end repeat
                return out
            end tell
        end findmail
        """
    /// Mail decides who a reply goes to, so it is checked against the address on the card before anything is sent.
    static let replySource = """
        on replymail(theID, theAddress, theSubject, theText)
            tell application "Mail"
                if (count of accounts) is 0 then return "none"
                set n to count of messages of inbox
                if n > \(searched) then set n to \(searched)
                repeat with i from 1 to n
                    set m to message i of inbox
                    if ((id of m) as text) is theID then
                        if theSubject is not "" and not (((subject of m) as text) starts with theSubject) then return "gone"
                        set r to reply m opening window false reply to all false
                        set theTo to address of every to recipient of r
                        if (count of theTo) is not 1 or (count of cc recipients of r) is not 0 or (count of bcc recipients of r) is not 0 or (item 1 of theTo) is not theAddress then
                            try
                                delete r
                            end try
                            return "changed"
                        end if
                        set content of r to theText
                        if (send r) then return "sent"
                        return "failed"
                    end if
                end repeat
                return "gone"
            end tell
        end replymail
        """
    static let noAccount = "Mail has no email account yet. Add yours in System Settings → Internet Accounts."

    func unread() async throws -> MailBox {
        Self.parse(try await ScriptRunner.shared.run(Self.unreadSource, app: "Mail") ?? "")
    }

    func send(to address: String, subject: String, text: String) async throws {
        switch try await ScriptRunner.shared.run(Self.sendSource, app: "Mail", handler: "sendmail", parameters: [address, subject, text]) {
        case "sent": return
        case "none": throw ActionFailure(message: Self.noAccount)
        default: throw ActionFailure(message: "failed")
        }
    }

    func find(_ name: String) async throws -> [FoundMail] {
        let raw = try await ScriptRunner.shared.run(Self.findSource, app: "Mail", handler: "findmail", parameters: [name]) ?? ""
        if raw == "none" { throw ActionFailure(message: Self.noAccount) }
        return Self.found(raw)
    }

    func reply(id: String, address: String, subject: String, text: String) async throws {
        switch try await ScriptRunner.shared.run(Self.replySource, app: "Mail", handler: "replymail", parameters: [id, address, subject, text]) {
        case "sent": return
        case "none": throw ActionFailure(message: Self.noAccount)
        case "gone": throw ActionFailure(message: "that email is gone")
        case "changed": throw ActionFailure(message: "that reply would go somewhere else")
        default: throw ActionFailure(message: "failed")
        }
    }

    nonisolated static func found(_ raw: String) -> [FoundMail] {
        raw.split(separator: "\u{1E}").compactMap { row in
            let p = row.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard p.count == 5, !p[0].isEmpty, p[0].allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
            let back = bare(p[2])
            return FoundMail(id: p[0], from: name(p[1]), address: back.isEmpty ? bare(p[1]) : back, sender: bare(p[1]), subject: p[3], text: p[4])
        }
    }

    /// "Dana Lee <dana@example.com>" is dana@example.com. Empty when there isn't exactly one address.
    nonisolated static func bare(_ sender: String) -> String {
        let inside = sender.lastIndex(of: "<").map { sender[sender.index(after: $0)...].prefix { $0 != ">" } } ?? Substring(sender)
        let a = inside.trimmingCharacters(in: .whitespaces)
        return a.filter { $0 == "@" }.count == 1 && !a.contains(where: { $0.isWhitespace || $0 == "," }) ? a : ""
    }

    nonisolated static func parse(_ raw: String) -> MailBox {
        if raw == "none" { return .noAccount }
        return .unread(raw.split(separator: "\u{1E}").map { row in
            let parts = row.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            return MailItem(from: name(parts[0]), subject: parts.count > 1 ? parts[1] : "")
        })
    }

    /// "Dana Lee <dana@example.com>" is Dana Lee.
    nonisolated static func name(_ sender: String) -> String {
        let name = sender.split(separator: "<", omittingEmptySubsequences: false).first.map(String.init) ?? sender
        let clean = name.trimmingCharacters(in: CharacterSet(charactersIn: " \""))
        return clean.isEmpty ? sender.trimmingCharacters(in: CharacterSet(charactersIn: " <>")) : clean
    }
}

/// list_mail: who wrote and about what. find_mail: the newest from one person. reply_email: a reply to one of those. A new email goes through PeopleActions, which checks the address.
final class MailActions: ActionRunner {
    let tools: Set<String> = ["list_mail", "find_mail", "reply_email"]
    private let mail: any MailApp
    init(mail: any MailApp) { self.mail = mail }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        if req.tool == "find_mail" {
            let list = try await mail.find(req.args["name"]?.string ?? "").prefix(8).map { m -> JSONValue in
                .object(["id": .string(m.id), "from": .string(String(m.from.prefix(80))), "address": .string(m.address), "sender": .string(m.sender),
                         "subject": .string(String(m.subject.prefix(160))), "text": .string(String(m.text.prefix(6000)))])
            }
            return RunOutcome(result: .object(["mail": .array(Array(list))]), undo: nil)
        }
        if req.tool == "reply_email" {
            guard let id = req.args["id"]?.string, !id.isEmpty, id.allSatisfy({ ("0"..."9").contains($0) }),
                  let handle = req.args["handle"]?.string, !handle.isEmpty, SystemMail.bare(handle) == handle,
                  let text = req.args["text"]?.string, !text.isEmpty else { throw ActionFailure(message: "failed") }
            try await mail.reply(id: id, address: handle, subject: req.args["subject"]?.string ?? "", text: text)
            return RunOutcome(result: .object(["done": .bool(true)]), undo: nil)
        }
        switch try await mail.unread() {
        case .noAccount: throw ActionFailure(message: SystemMail.noAccount)
        case .unread(let items):
            let list = items.prefix(10).map { JSONValue.object(["from": .string(String($0.from.prefix(80))), "subject": .string(String($0.subject.prefix(160)))]) }
            return RunOutcome(result: .object(["unread": .number(Double(items.count)), "mail": .array(Array(list))]), undo: nil)
        }
    }
}
