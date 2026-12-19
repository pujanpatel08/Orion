import Testing
import Foundation
@testable import Orion

@Suite struct BrainHandshakeTests {
    @Test func helloProofMatchesThePythonVector() {
        #expect(BrainToken.helloProof(token: String(repeating: "0123456789abcdef", count: 4))
                == "3757bbd3cd6e84dc93d4e57c888e4b582e0d6062a2988eabacc8c9b382f30999")
    }
    @Test func tokenIs64LowercaseHex() {
        let a = BrainToken.generate(), b = BrainToken.generate()
        #expect(a.wholeMatch(of: /[0-9a-f]{64}/) != nil && a != b)
    }
    @Test func handshakeLineHasExactKeys() throws {
        let line = try BrainHandshake(token: "t", ollamaUrl: "http://127.0.0.1:5", dataDir: "/d", logDir: "/l", tz: "UTC", model: "m").jsonLine()
        #expect(line.hasSuffix("\n") && line.dropLast().contains("\n") == false)
        let obj = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
        #expect(Set(obj.keys) == ["v", "token", "ollama_url", "data_dir", "log_dir", "tz", "model"])
    }
}
