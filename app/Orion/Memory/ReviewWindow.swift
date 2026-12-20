import SwiftUI

/// Lists facts an import found so the owner can keep, edit or drop each before it is remembered.
struct ReviewWindow: View {
    let model: ReviewModel
    let brain: any BrainRPC
    let close: () -> Void
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.rows.isEmpty ? "Nothing waiting for review." : "Keep what Orion should remember.")
                .font(.headline)
            List(model.rows) { row in
                HStack(alignment: .top, spacing: 10) {
                    Toggle("Keep", isOn: Binding(get: { row.keep }, set: { model.setKeep(row.id, $0) }))
                        .labelsHidden()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.fact.category.capitalized).font(.caption).foregroundStyle(.secondary)
                        TextField("Fact", text: Binding(get: { row.text }, set: { model.setText(row.id, $0) }),
                                  axis: .vertical)
                            .disabled(!row.keep)
                        if row.fact.evidence != row.fact.text {
                            Text(row.fact.evidence).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        }
                        if let w = row.fact.warning {
                            Text(w).font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { close() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || model.rows.isEmpty)
            }
        }
        .padding(16)
        .frame(minWidth: 520, minHeight: 380)
        .task { try? await model.refresh(using: brain) }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            _ = try await model.save(using: brain)
            error = nil
            close()
        } catch {
            self.error = "Couldn't save. Is Orion's brain running?"
        }
    }
}
