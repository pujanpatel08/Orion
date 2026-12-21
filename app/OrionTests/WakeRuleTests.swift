import Foundation
import Testing
@testable import Orion

struct WakeRuleTests {
    @Test(arguments: [
        ("Hey Orion, what time is it in Tokyo?", WakeMatch.command("Hey Orion, what time is it in Tokyo?")),
        ("hey ryan what time is it in tokyo", .command("hey Orion what time is it in tokyo")),
        ("OK Orion set a timer for 10 minutes", .command("OK Orion set a timer for 10 minutes")),
        ("Hey Orion, 42", .command("Hey Orion, 42")),
        ("Okay, Ryan.", .bare), ("Orion", .bare), ("  hey orion!  ", .bare),
        ("Ryanair has cheap flights", .none), ("Orion's belt is bright tonight", .none),
        ("I told Ryan about it", .none), ("hey there orion", .none), ("", .none), ("...", .none),
    ])
    func wakeRule(_ input: String, _ expected: WakeMatch) { #expect(WakeRule.match(input) == expected) }
}
