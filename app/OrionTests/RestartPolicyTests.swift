import Testing
import Foundation
@testable import Orion

@Suite struct RestartPolicyTests {
    @Test func backoffThenGiveUp() {
        var r = RestartPolicy(); let t = Date()
        let d = (0..<6).map { r.delayAfterCrash(at: t.addingTimeInterval(Double($0)), uptime: 1) }
        #expect(d == [0.5, 1, 2, 4, 8, nil])
    }
    @Test func stableUptimeResets() {
        var r = RestartPolicy(); let t = Date()
        _ = r.delayAfterCrash(at: t, uptime: 1); _ = r.delayAfterCrash(at: t, uptime: 1)
        #expect(r.delayAfterCrash(at: t.addingTimeInterval(70), uptime: 65) == 0.5)
    }
}
