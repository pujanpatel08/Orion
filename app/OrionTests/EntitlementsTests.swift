import Testing
import Foundation
import Security
@testable import Orion

@Suite struct EntitlementsTests {
    @Test func infoPlistHasTheTwoUsageStrings() {
        let info = Bundle(for: BundleToken.self).infoDictionary ?? [:]
        let host = Bundle.main.infoDictionary ?? [:]
        let all = info.merging(host) { a, _ in a }
        #expect((all["NSRemindersFullAccessUsageDescription"] as? String)?.isEmpty == false)
        #expect((all["NSCalendarsFullAccessUsageDescription"] as? String)?.isEmpty == false)
        #expect((all["NSContactsUsageDescription"] as? String)?.isEmpty == false)
    }

    @Test func entitlementsFileHasTheCalendarsKey() throws {
        // The entitlements file is a build input; the signed app carries the same keys. The app target's
        // plist is read from the source tree so the test also works when the debug build is ad-hoc signed.
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appending(path: "Orion/Orion.entitlements"))
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["com.apple.security.personal-information.calendars"] as? Bool == true)
        #expect(plist["com.apple.security.device.audio-input"] as? Bool == true)
        #expect(plist["com.apple.security.automation.apple-events"] as? Bool == true)
        #expect(plist["com.apple.security.personal-information.location"] as? Bool == true)
        #expect(plist["com.apple.security.personal-information.addressbook"] as? Bool == true)
        #expect(plist.count == 5)
    }

    @Test func signedHostCarriesTheCalendarsKeyWhenSigned() {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let d = info as? [String: Any], let ents = d[kSecCodeInfoEntitlementsDict as String] as? [String: Any] else { return }
        // An ad-hoc test host may have no entitlements dictionary; when it has one, it must have the key.
        if ents.isEmpty { return }
        #expect(ents["com.apple.security.personal-information.calendars"] as? Bool == true)
    }
}

private final class BundleToken {}
