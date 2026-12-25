import Foundation

nonisolated struct MailItem: Equatable, Sendable { let from: String; let subject: String }

nonisolated enum MailBox: Equatable, Sendable {
    case noAccount
    /// The unread ones among the newest messages, newest first.
    case unread([MailItem])
}

protocol MailApp: AnyObject {
    func unread() async throws -> MailBox
    func send(to address: String, subject: String, text: String) async throws
}

/// Mail by fixed scripts. Addresses and text only ever go in as parameters.
final class SystemMail: MailApp {
    static let looked = 40
    static let unreadSource = """
        tell application "Mail"
            if (count of accounts) is 0 then return "none"
            set out to ""
            set n to count of messages of inbox
            if n > \(looked) then set n to \(looked)
            repeat with i from 1 to n
                set m to message i of inbox
                if read status of m is false then set out to out & (sender of m) & (character id 31) & (subject of m) & (character id 30)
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

/// list_mail: who wrote and about what. Sending goes through PeopleActions, which checks the address.
final class MailActions: ActionRunner {
    let tools: Set<String> = ["list_mail"]
    private let mail: any MailApp
    init(mail: any MailApp) { self.mail = mail }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        switch try await mail.unread() {
        case .noAccount: throw ActionFailure(message: SystemMail.noAccount)
        case .unread(let items):
            let list = items.prefix(10).map { JSONValue.object(["from": .string(String($0.from.prefix(80))), "subject": .string(String($0.subject.prefix(160)))]) }
            return RunOutcome(result: .object(["unread": .number(Double(items.count)), "mail": .array(Array(list))]), undo: nil)
        }
    }
}
