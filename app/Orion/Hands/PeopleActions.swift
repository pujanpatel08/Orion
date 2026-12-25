import AppKit
import Contacts
import Foundation

nonisolated struct ContactInfo: Equatable, Sendable {
    let name: String
    var nickname = ""
    /// The number a text or call goes to: the iPhone one, then mobile, then the first.
    var phone = ""
    var email = ""
}

nonisolated enum ContactError: Error, Equatable, Sendable { case denied, failed }

protocol ContactBook: AnyObject {
    func matching(_ name: String) async throws -> [ContactInfo]
}

protocol MessageSending: AnyObject {
    func send(_ text: String, to handle: String) async throws
    func call(_ url: URL) -> Bool
}

final class SystemContacts: ContactBook {
    func matching(_ name: String) async throws -> [ContactInfo] {
        let store = CNContactStore()
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: break
        case .notDetermined:
            guard (try? await store.requestAccess(for: .contacts)) == true else { throw ContactError.denied }
        default: throw ContactError.denied
        }
        return try await Task.detached { try Self.fetch(name) }.value
    }

    nonisolated private static func fetch(_ name: String) throws -> [ContactInfo] {
        let keys = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName), CNContactNicknameKey as CNKeyDescriptor,
                    CNContactPhoneNumbersKey as CNKeyDescriptor, CNContactEmailAddressesKey as CNKeyDescriptor]
        do {
            return try CNContactStore().unifiedContacts(matching: CNContact.predicateForContacts(matchingName: name), keysToFetch: keys).map { c in
                let phones = c.phoneNumbers.map { (label: $0.label ?? "", value: $0.value.stringValue) }
                return ContactInfo(name: CNContactFormatter.string(from: c, style: .fullName) ?? c.nickname, nickname: c.nickname,
                                   phone: PeopleActions.best(phones), email: (c.emailAddresses.first?.value as String?) ?? "")
            }
        } catch { throw ContactError.failed }
    }
}

final class SystemMessages: MessageSending {
    /// The number and the text only ever go in as parameters.
    static let source = """
        on sendtext(theHandle, theText)
            tell application "Messages"
                set theService to 1st account whose service type = iMessage
                send theText to participant theHandle of theService
            end tell
        end sendtext
        """
    func send(_ text: String, to handle: String) async throws {
        try await ScriptRunner.shared.run(Self.source, app: "Messages", handler: "sendtext", parameters: [handle, text])
    }
    func call(_ url: URL) -> Bool { NSWorkspace.shared.open(url) }
}

/// find_contact, send_message, send_email, start_call. The policy makes all but the first ask every time. What the card showed is
/// checked against Contacts again here, so a number can't be passed off as someone it doesn't belong to.
final class PeopleActions: ActionRunner {
    let tools: Set<String> = ["find_contact", "send_message", "start_call", "send_email"]
    static let denied = "Orion isn't allowed to use Contacts. Allow it in Privacy & Security → Contacts."
    static let cap = 10
    private let book: any ContactBook
    private let messages: any MessageSending
    private let mail: (any MailApp)?

    init(book: any ContactBook, messages: any MessageSending, mail: (any MailApp)? = nil) {
        self.mail = mail
        self.book = book
        self.messages = messages
    }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        if req.tool == "find_contact" {
            let found = try await lookUp(req.args["name"]?.string ?? "").prefix(Self.cap).map { c -> JSONValue in
                .object(["name": .string(c.name), "nickname": .string(c.nickname), "phone": .string(c.phone), "email": .string(c.email)])
            }
            return RunOutcome(result: .object(["contacts": .array(Array(found))]), undo: nil)
        }
        let to = req.args["to"]?.string ?? "", handle = req.args["handle"]?.string ?? ""
        if req.tool == "send_email" {
            // An address the owner said in full names itself; any other has to be that person's.
            let theirs = to == handle ? true : try await lookUp(to).contains { $0.name == to && $0.email == handle }
            guard theirs, handle.contains("@"), let address = Self.address(handle) else { throw ActionFailure(message: "not that contact") }
            guard let mail, let text = req.args["text"]?.string, !text.isEmpty else { throw ActionFailure(message: "failed") }
            try await mail.send(to: address, subject: req.args["subject"]?.string ?? "", text: text)
            return RunOutcome(result: .object(["done": .bool(true)]), undo: nil)
        }
        let known = try await lookUp(to).contains { $0.name == to && ($0.phone == handle || $0.email == handle) }
        guard known, let address = Self.address(handle) else { throw ActionFailure(message: "not that contact") }
        if req.tool == "send_message" {
            guard let text = req.args["text"]?.string, !text.isEmpty else { throw ActionFailure(message: "failed") }
            try await messages.send(text, to: address)
        } else {
            guard let url = Self.callURL(address, video: req.args["video"] == .bool(true)), messages.call(url) else { throw ActionFailure(message: "failed") }
        }
        return RunOutcome(result: .object(["done": .bool(true)]), undo: nil)
    }

    private func lookUp(_ name: String) async throws -> [ContactInfo] {
        do { return try await book.matching(name) } catch ContactError.denied { throw ActionFailure(message: Self.denied) }
    }

    nonisolated static func best(_ phones: [(label: String, value: String)]) -> String {
        for wanted in [CNLabelPhoneNumberiPhone, CNLabelPhoneNumberMobile] {
            if let p = phones.first(where: { $0.label == wanted }) { return p.value }
        }
        return phones.first?.value ?? ""
    }

    /// A number as digits with its country code, or an email address. Nil when it is neither.
    nonisolated static func address(_ handle: String, region: String? = Locale.current.region?.identifier) -> String? {
        if handle.contains("@") { return handle.contains(where: \.isWhitespace) ? nil : handle }
        guard handle.allSatisfy({ $0.isWhitespace || "+-().0123456789".contains($0) }) else { return nil }
        let digits = handle.filter { "0123456789".contains($0) }
        guard digits.count >= 3 else { return nil }
        if handle.contains("+") { return "+" + digits }
        if region == "US" || region == "CA" {
            if digits.count == 10 { return "+1" + digits }
            if digits.count == 11, digits.hasPrefix("1") { return "+" + digits }
        }
        return digits
    }

    nonisolated static func callURL(_ address: String, video: Bool) -> URL? {
        let scheme = video ? "facetime" : address.contains("@") ? "facetime-audio" : "tel"
        guard let safe = address.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "+@.-_"))) else { return nil }
        return URL(string: scheme == "tel" ? "tel:\(safe)" : "\(scheme)://\(safe)")
    }
}
