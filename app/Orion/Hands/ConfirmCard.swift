import SwiftUI

extension ActionRequest {
    /// Why Orion is asking, in plain words.
    var reasonLine: String? {
        switch reason {
        case "not_named": "You didn't ask for this one."
        case "tainted": "This conversation read text from outside Orion."
        case "changes_app": "This does something in another app."
        case "leaves_mac": "This leaves your Mac and can't be undone."
        default: nil
        }
    }
}

/// The card shown while an action waits for the owner's yes: the summary, its target and why it
/// asks, with Run (Command-Return) and Cancel (Escape).
struct ConfirmCard: View {
    let confirm: ConfirmationCenter
    @State private var expanded: Set<String> = []

    var body: some View {
        if let r = confirm.pending {
            VStack(alignment: .leading, spacing: 6) {
                Text(r.summary).font(.headline)
                let rows = CardRows.rows(for: r)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(rows) { row in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(row.label): ").font(.caption.bold()).foregroundStyle(.secondary)
                                + Text(expanded.contains(row.id) ? row.full : row.preview).font(.callout.monospaced())
                                if row.isLong && !expanded.contains(row.id) {
                                    Button("Show all") { expanded.insert(row.id) }.buttonStyle(.link).font(.caption)
                                }
                            }
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxHeight: 150)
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
                    // Command-Return, not Return: a Return typed in the composer can't approve a card.
                    Button("Run") { confirm.clickRun() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent)
                        .disabled(rows.contains { $0.isLong && !expanded.contains($0.id) })
                        .accessibilityIdentifier("confirm-run")
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("confirm-card")
            .id(r.callId)
        } else if let notice = confirm.notice {
            Text(notice).font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
