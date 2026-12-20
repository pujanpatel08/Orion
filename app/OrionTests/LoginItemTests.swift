import Foundation
import Testing
@testable import Orion

@Suite struct LoginItemTests {
    @Test func onlyTheInstalledCopyRegisters() {
        #expect(LoginItem.canRegister(bundleURL: URL(filePath: "/Applications/Orion.app")))
        #expect(LoginItem.canRegister(bundleURL: URL(filePath: "/Applications/Orion.app/")))
        #expect(!LoginItem.canRegister(bundleURL: URL(filePath: "/Users/x/Orion/build/dd.noindex/Build/Products/Debug/Orion.app")))
    }

    @Test func pathTricksDoNotPass() {
        #expect(!LoginItem.canRegister(bundleURL: URL(filePath: "/Applications/Orion.app.bak")))
        #expect(!LoginItem.canRegister(bundleURL: URL(filePath: "/Applications/Other/Orion.app")))
        #expect(LoginItem.canRegister(bundleURL: URL(filePath: "/Applications/../Applications/Orion.app")))
    }
}
