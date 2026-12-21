import Testing
@testable import Orion

struct HoldDetectorTests {
    private let t0 = ContinuousClock.now

    @Test func releaseBefore300msIsATap() {
        var d = HoldDetector()
        d.keyDown(at: t0)
        #expect(d.keyUp(at: t0 + .milliseconds(299)) == false)
    }

    @Test func releaseAfter300msIsAHold() {
        var d = HoldDetector()
        d.keyDown(at: t0)
        #expect(d.isHold(at: t0 + .milliseconds(301)))
        #expect(d.keyUp(at: t0 + .milliseconds(301)) == true)
    }

    @Test func keyRepeatKeepsTheFirstPress() {
        var d = HoldDetector()
        d.keyDown(at: t0)
        d.keyDown(at: t0 + .milliseconds(200))
        #expect(d.keyUp(at: t0 + .milliseconds(350)) == true)
        #expect(!d.isDown)
    }
}
