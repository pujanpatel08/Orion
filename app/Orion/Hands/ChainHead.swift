import Foundation
import Security

/// Where the audit chain's newest hash is kept, outside the log file, so a rewritten log is noticed.
protocol ChainHeadStore: AnyObject {
    func get() -> String?
    func set(_ hash: String)
}

final class MemoryChainHead: ChainHeadStore {
    private var value: String?
    init(_ value: String? = nil) { self.value = value }
    func get() -> String? { value }
    func set(_ hash: String) { value = hash }
}

/// A generic-password keychain item owned by this app (no prompt, no provisioning profile).
final class KeychainChainHead: ChainHeadStore {
    static let service = "dev.pujanpatel08.orion.audit"
    private let account: String

    init(account: String = AppEnvironment.isDebugBuild ? "chain-head-debug" : "chain-head") { self.account = account }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: Self.service, kSecAttrAccount: account]
    }

    func get() -> String? {
        var q = query
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func set(_ hash: String) {
        let data = Data(hash.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query
            q[kSecValueData] = data
            q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlocked
            SecItemAdd(q as CFDictionary, nil)
        }
    }
}
