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
        ("I told Ryan about it", .none), ("", .none), ("...", .none),
        // other greetings, and fillers before them
        ("Hi Orion, what's on my calendar", .command("Hi Orion, what's on my calendar")),
        ("hello orion", .bare), ("yo orion play some music", .command("yo orion play some music")),
        ("hey there orion", .bare), ("Excuse me, Orion, is it raining?", .command("Excuse me, Orion, is it raining?")),
        ("um, hey Orion, what's 2 plus 2", .command("um, hey Orion, what's 2 plus 2")),
        ("hi ryan what time is it", .command("hi Orion what time is it")),
        // common mishearings of the name
        ("Hey Orian, set a timer", .command("Hey Orian, set a timer")), ("Oreon.", .bare),
        ("hey o'ryan what's the weather", .command("hey o'ryan what's the weather")),
        // a greeting partway through a sentence
        ("so hey Orion, can you check my email", .command("so hey Orion, can you check my email")),
        ("okay so hey orion", .bare),
        // the name at the end, set off by a comma
        ("What time is it in Tokyo, Orion?", .command("What time is it in Tokyo, Orion?")),
        ("can you hear me, orion", .command("can you hear me, orion")),
        ("Hey, Orion.", .bare), ("um, okay, orion", .bare),
        // must stay quiet
        ("I was looking at Orion last night", .none), ("Orion's belt has three stars", .none),
        ("thanks, Ryan", .none), ("hey, did Ryan call", .none), ("we flew Ryanair, Ryan said", .none),
        ("the orion nebula is pretty", .none),
    ])
    func wakeRule(_ input: String, _ expected: WakeMatch) { #expect(WakeRule.match(input) == expected) }
}
