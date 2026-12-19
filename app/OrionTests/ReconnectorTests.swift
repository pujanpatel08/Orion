import Testing
import Foundation
@testable import Orion

@Suite struct ReconnectorTests {
    struct Down: Error {}
    @Test func reconnectsAfterSocketDrop() async {
        var attempts = 0; var slept: [TimeInterval] = []
        let r = Reconnector(sleep: { slept.append($0) }, brainIsReady: { true },
                            connect: { attempts += 1; if attempts < 3 { throw Down() } })
        #expect(await r.run() && attempts == 3 && slept == [0.5, 1, 2])
    }
    @Test func stopsWhenTheBrainIsNotReady() async {
        var attempts = 0
        let r = Reconnector(sleep: { _ in }, brainIsReady: { false }, connect: { attempts += 1 })
        #expect(await r.run() == false && attempts == 0)
    }
    @Test func givesUpAfterTheLastDelay() async {
        let r = Reconnector(sleep: { _ in }, brainIsReady: { true }, connect: { throw Down() })
        #expect(await r.run() == false)
    }
}
