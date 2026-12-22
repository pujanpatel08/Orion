import Foundation

/// The owner's words the policy judges a request by.
nonisolated enum OwnerWords {
    private static let yes = try! NSRegularExpression(
        pattern: #"^(?:hey orion[,.!]?\s+)?(?:yes|yeah|yep|yup|sure|ok|okay|do it|go ahead|please do)(?:[,\s]+(?:please|do it|go ahead|(?:quit|close|open|play|pause) (?:it|that)))?[\s.!]*$"#,
        options: [.caseInsensitive])

    /// The latest thing the owner asked. A plain "yes" names nothing itself, so it stands for the
    /// request before it. The brain still asks first for anything the model chose on a "yes".
    static func latest(_ said: [String]) -> String? {
        said.last { yes.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) == nil } ?? said.last
    }

    @MainActor static func request(_ turns: [ChatStore.Turn]) -> String? {
        latest(turns.filter { $0.role == .user }.map(\.text))
    }
}
