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

    @Test func turningOffSkipsWhatIsNotRegistered() {
        #expect(LoginItem.action(on: false, status: .notRegistered) == .none)
        #expect(LoginItem.action(on: false, status: .notFound) == .none)
        #expect(LoginItem.action(on: false, status: .enabled) == .unregister)
        #expect(LoginItem.action(on: false, status: .requiresApproval) == .unregister)
    }

    @Test func turningOnRegistersUnlessEnabled() {
        #expect(LoginItem.action(on: true, status: .notRegistered) == .register)
        #expect(LoginItem.action(on: true, status: .requiresApproval) == .register)
        #expect(LoginItem.action(on: true, status: .enabled) == .none)
    }
}
