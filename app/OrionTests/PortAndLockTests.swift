import Testing
import Foundation
@testable import Orion

@Suite struct PortAndLockTests {
    @Test func freePort() throws { #expect(try PortPicker.freeLoopbackPort() > 1024) }
    @Test func secondLockFails() throws {
        let url = try makeTempHome().appending(path: "app.lock")
        let a = SingleInstanceLock.acquire(url)
        #expect(a != nil && SingleInstanceLock.acquire(url) == nil)
        a?.release()
        #expect(SingleInstanceLock.acquire(url) != nil)
    }
}
