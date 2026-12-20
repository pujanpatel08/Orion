import Foundation
import Testing
@testable import Orion

@Suite struct ReviewModelTests {
    func fact(_ id: String, _ text: String, keep: Bool = true) -> Fact {
        Fact(id: id, category: "preference", text: text, evidence: text, confidence: 0.9, sensitive: false, warning: nil,
             defaultKeep: keep, origin: "import:about_me", source: "about.md", validFrom: nil)
    }
    @Test func decisionMapping() {
        let m = ReviewModel()
        m.load([fact("a", "A."), fact("b", "B."), fact("c", "C."), fact("d", "D."), fact("e", "E.", keep: false)])
        m.setText("b", "  Bee.  "); m.setKeep("c", false); m.setText("d", "   ")
        #expect(m.decisions() == [Decision(id: "a", action: .keep, text: nil), Decision(id: "b", action: .edit, text: "Bee."),
                                  Decision(id: "c", action: .drop, text: nil), Decision(id: "d", action: .drop, text: nil),
                                  Decision(id: "e", action: .drop, text: nil)])
    }
}
