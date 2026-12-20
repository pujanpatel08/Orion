import Foundation
@testable import Orion

/// Records every call (params as sorted-key JSON) and answers with a canned reply per method.
final class FakeBrain: BrainRPC {
    var calls: [(method: String, params: String)] = []
    var replies: [String: Result<String, BrainClientError>] = [:]

    func call<P: Encodable, R: Decodable>(_ method: String, _ params: P, as: R.Type) async throws -> R {
        let data = try RPCCoding.encoder.encode(params)
        calls.append((method, String(decoding: data, as: UTF8.self)))
        switch replies[method] {
        case .success(let json): return try RPCCoding.decoder.decode(R.self, from: Data(json.utf8))
        case .failure(let e): throw e
        case nil: throw BrainClientError.disconnected
        }
    }
}
