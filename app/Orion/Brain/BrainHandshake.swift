import Foundation
import CryptoKit
import Security

nonisolated struct BrainHandshake: Codable, Equatable {
    var v = 1
    let token, ollamaUrl, dataDir, logDir, tz, model: String

    /// One line of JSON (sorted keys, snake case) plus a newline.
    func jsonLine() throws -> String {
        String(decoding: try RPCCoding.encoder.encode(self), as: UTF8.self) + "\n"
    }
}

nonisolated struct BrainReady: Codable, Equatable {
    let v, port, pid: Int
}

nonisolated enum BrainToken {
    static func generate() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func helloProof(token: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("orion-brain-hello".utf8),
                                                  using: SymmetricKey(data: Data(token.utf8)))
        return mac.map { String(format: "%02x", $0) }.joined()
    }
}
