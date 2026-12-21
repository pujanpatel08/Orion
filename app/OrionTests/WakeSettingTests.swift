import Foundation
import Testing
@testable import Orion

struct WakeSettingTests {
    @Test func wakeDefaultsOff() {
        let name = "orion.test.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        defer { d.removePersistentDomain(forName: name) }
        #expect(WakeSetting.isOn(d) == false)
        d.set(true, forKey: WakeSetting.key)
        #expect(WakeSetting.isOn(d))
    }
}
