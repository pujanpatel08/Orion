import Foundation
import Observation

/// The review window's state: one row per pending fact, with the owner's keep/edit choice.
@Observable
final class ReviewModel {
    struct Row: Identifiable, Equatable {
        let fact: Fact
        var keep: Bool
        var text: String
        var id: String { fact.id }
    }

    private(set) var rows: [Row] = []

    func load(_ facts: [Fact]) {
        rows = facts.map { Row(fact: $0, keep: $0.defaultKeep, text: $0.text) }
    }

    func setKeep(_ id: String, _ keep: Bool) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[i].keep = keep
    }

    func setText(_ id: String, _ text: String) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[i].text = text
    }

    /// Not kept → drop; kept and unchanged → keep; kept but emptied → drop; kept and changed → edit.
    func decisions() -> [Decision] {
        rows.map { row in
            let trimmed = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !row.keep || trimmed.isEmpty { return Decision(id: row.id, action: .drop, text: nil) }
            if trimmed == row.fact.text { return Decision(id: row.id, action: .keep, text: nil) }
            return Decision(id: row.id, action: .edit, text: trimmed)
        }
    }

    func refresh(using brain: any BrainRPC) async throws {
        load(try await brain.call("memory.pending.list", EmptyParams(), as: PendingList.self).facts)
    }

    func save(using brain: any BrainRPC) async throws -> ResolveResult {
        let r = try await brain.call("memory.pending.resolve", ResolveParams(decisions: decisions()),
                                     as: ResolveResult.self)
        try await refresh(using: brain)
        return r
    }
}
