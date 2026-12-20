import SwiftUI

/// A text box for pasting a memory dump (notes, a chat export, anything) to import.
struct PasteImportView: View {
    let importer: ImportController
    let close: () -> Void
    @State private var text = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Paste anything Orion should learn about you.").font(.headline)
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 220)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { finish() }
                    .keyboardShortcut(.cancelAction)
                Button("Import") { Task { await submit() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(minWidth: 480, minHeight: 320)
    }

    private func submit() async {
        busy = true
        defer { busy = false }
        do {
            _ = try await importer.start(pastedText: text)
            finish()
        } catch let e as ImportStageError {
            error = e.errorDescription
        } catch {
            self.error = "Couldn't start the import. Is Orion's brain running?"
        }
    }

    private func finish() {
        text = ""
        error = nil
        close()
    }
}
