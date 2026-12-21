import SwiftUI

extension ActionRequest {
    /// What the action is aimed at, from its arguments: the app, address, path or title.
    var targetLine: String? {
        guard case .object(let o) = args else { return nil }
        for key in ["name", "url", "path", "title", "text", "query", "action"] {
            if case .string(let s)? = o[key], !s.isEmpty {
                return s.count > 90 ? String(s.prefix(90)) + "…" : s
            }
        }
        return nil
    }

    /// Why Orion is asking, in plain words.
    var reasonLine: String? {
        switch reason {
        case "not_named": "You didn't ask for this one."
        case "tainted": "This conversation read text from outside Orion."
        default: nil
        }
    }
}

/// The card shown while an action waits for the owner's yes: the summary, its target and why it
/// asks, with Run (Return) and Cancel (Escape).
struct ConfirmCard: View {
    let confirm: ConfirmationCenter

    var body: some View {
        if let r = confirm.pending {
            VStack(alignment: .leading, spacing: 6) {
                Text(r.summary).font(.headline)
                if let target = r.targetLine {
                    Text(target).font(.callout).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                }
                if let why = r.reasonLine {
                    Text(why).font(.caption).foregroundStyle(.secondary)
                }
                if confirm.pendingOrigin == .pushToTalk {
                    Text("Or hold the key and say yes or no.").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { confirm.click(.no) }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("confirm-cancel")
                    Button("Run") { confirm.click(.yes) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("confirm-run")
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("confirm-card")
        } else if let notice = confirm.notice {
            Text(notice).font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
