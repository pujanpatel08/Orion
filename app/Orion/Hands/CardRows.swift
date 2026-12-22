import Foundation

/// One "label: value" line on the confirmation card.
nonisolated struct CardRow: Identifiable, Equatable, Sendable {
    let label: String
    /// The whole value, with control and direction characters escaped.
    let full: String
    var id: String { label }
    /// Too long to show at a glance: Run stays off until the owner has expanded it.
    var isLong: Bool { full.count > CardRows.previewLimit }
    var preview: String { isLong ? String(full.prefix(CardRows.previewLimit)) + "…" : full }
}

/// What the card shows: every argument the action will run with, so a long address or a path
/// can't hide what Run would really do.
nonisolated enum CardRows {
    static let previewLimit = 160

    static func rows(for r: ActionRequest, resolve: (String) -> String? = { ActionPolicy.realFileInfo($0).resolvedPath }) -> [CardRow] {
        guard case .object(let o) = r.args else { return [] }
        var out: [CardRow] = []
        for key in o.keys.sorted() {
            switch o[key]! {
            case .string(let s):
                out.append(CardRow(label: key, full: escape(s)))
                if key == "url" {
                    out.append(CardRow(label: "host", full: escape(host(of: s) ?? "(none)")))
                    if looksDisguised(s) {
                        out.append(CardRow(label: "warning", full: "This address uses non-English letters and may imitate another site."))
                    }
                }
                if key == "path" {
                    let expanded = ActionPolicy.normpath(ActionPolicy.expanduser(s))
                    out.append(CardRow(label: "full path", full: escape(resolve(expanded) ?? expanded)))
                }
            case .number(let n): out.append(CardRow(label: key, full: n == n.rounded() ? String(Int(n)) : String(n)))
            case .bool(let b): out.append(CardRow(label: key, full: b ? "yes" : "no"))
            case .null: break
            default: out.append(CardRow(label: key, full: "(structured)"))
            }
        }
        return out
    }

    /// The host in its ASCII form (xn-- for international names), which is what the browser connects to.
    static func host(of raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Lowercased so an upper-case XN-- label is still caught and shown the way the browser uses it.
        return (URL(string: s)?.host ?? URLComponents(string: s)?.host ?? URLBits.parse(s).host)?.lowercased()
    }

    /// A host with non-ASCII letters or an xn-- label can imitate another site.
    static func looksDisguised(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let unicodeHost = URLBits.parse(s).host ?? ""
        let asciiHost = host(of: s) ?? ""
        return !unicodeHost.allSatisfy(\.isASCII) || !asciiHost.allSatisfy(\.isASCII)
            || asciiHost.split(separator: ".").contains { $0.hasPrefix("xn--") }
    }

    /// Control, format (direction overrides, zero-width), line and paragraph separator characters
    /// show as \u{...} so the text can't pretend to be something else.
    static func escape(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            switch u.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned:
                out += "\\u{" + String(u.value, radix: 16, uppercase: true) + "}"
            default: out.unicodeScalars.append(u)
            }
        }
        return out
    }
}
