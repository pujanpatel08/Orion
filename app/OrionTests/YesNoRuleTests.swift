import Testing
@testable import Orion

struct YesNoRuleTests {
    @Test(arguments: [
        ("yes", YesNo.yes), ("Yes.", .yes), ("yeah", .yes), ("yep", .yes), ("sure", .yes), ("do it", .yes),
        ("go ahead", .yes), ("run it", .yes), ("yes please", .yes), ("yeah do it", .yes), ("Yes, Orion.", .yes),
        ("orion yes", .yes), ("YES!", .yes),
        ("no", .no), ("nope", .no), ("cancel", .no), ("don't", .no), ("Don’t.", .no), ("stop", .no),
        ("no thanks", .no), ("No, thanks!", .no), ("no Orion", .no),
    ])
    func matches(_ text: String, _ expected: YesNo) {
        #expect(YesNoRule.match(text) == expected)
    }

    @Test(arguments: ["", "  ", ".", "yes but change the time", "no wait", "yes no", "maybe", "what time is it", "orion", "hey orion yes",
                      "yes and open mail", "do it tomorrow"])
    func rejects(_ text: String) {
        #expect(YesNoRule.match(text) == nil)
    }
}
