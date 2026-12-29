import Foundation
import Security

/// Where the ElevenLabs key is kept. Never in settings files, logs or the brain.
protocol SecretStore: AnyObject {
    /// Looks without reading the key itself.
    func exists() -> Bool
    func get() -> String?
    func set(_ value: String) -> Bool
    func remove() -> Bool
}

final class KeychainSecret: SecretStore {
    static let service = "dev.pujanpatel08.orion.elevenlabs"
    private let account: String
    private var cached: String?

    init(account: String = AppEnvironment.isDebugBuild ? "api-key-debug" : "api-key") { self.account = account }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: Self.service, kSecAttrAccount: account]
    }

    func exists() -> Bool { SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess }

    func get() -> String? {
        if let cached { return cached }
        var q = query
        q[kSecReturnData] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        cached = String(data: data, encoding: .utf8)
        return cached
    }

    func set(_ value: String) -> Bool {
        let data = Data(value.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query
            q[kSecValueData] = data
            q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlocked
            status = SecItemAdd(q as CFDictionary, nil)
        }
        cached = status == errSecSuccess ? value : nil
        return status == errSecSuccess
    }

    func remove() -> Bool {
        cached = nil
        return [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(query as CFDictionary))
    }
}
