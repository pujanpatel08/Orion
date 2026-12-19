import Foundation
import Observation

protocol BrainRPC: AnyObject {
    func call<P: Encodable, R: Decodable>(_ method: String, _ params: P, as: R.Type) async throws -> R
}

enum BrainClientError: Error, Equatable {
    case handshakeFailed, disconnected, timeout, rpc(code: Int, message: String)
}

private struct RequestEnvelope<Q: Encodable>: Encodable {
    let jsonrpc = "2.0"; let id: Int; let method: String; let params: Q
}

@Observable
final class BrainClient: BrainRPC {
    private(set) var isConnected = false
    @ObservationIgnored var onNotification: ((BrainNotification) -> Void)?
    @ObservationIgnored var onDisconnect: (() -> Void)?

    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var nextId = 1
    @ObservationIgnored private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    @ObservationIgnored private var explicitClose = false

    static let callTimeout: Duration = .seconds(30)

    func connect(port: Int, token: String) async throws {
        disconnect()
        explicitClose = false
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 5
        let session = URLSession(configuration: config)
        var request = URLRequest(url: URL(string: "ws://127.0.0.1:\(port)/rpc")!)
        request.setValue(token, forHTTPHeaderField: "X-Orion-Token")
        let socket = session.webSocketTask(with: request)
        self.session = session
        self.socket = socket
        socket.resume()

        let first: URLSessionWebSocketTask.Message
        do {
            first = try await Self.receiveWithin(.seconds(5), socket)
        } catch {
            abandon(socket, session)
            throw BrainClientError.handshakeFailed
        }
        // A newer connect() or a disconnect() ran while this one waited for the hello.
        guard self.socket === socket, !explicitClose else {
            abandon(socket, session)
            throw BrainClientError.disconnected
        }
        guard Self.isValidHello(first, token: token) else {
            abandon(socket, session)
            throw BrainClientError.handshakeFailed
        }
        isConnected = true
        readTask = Task { [weak self] in await self?.readLoop(socket) }
    }

    func disconnect() {
        explicitClose = true
        let had = socket != nil
        teardown()
        if had { failPending() }
    }

    func call<P: Encodable, R: Decodable>(_ method: String, _ params: P, as: R.Type) async throws -> R {
        guard let socket, isConnected else { throw BrainClientError.disconnected }
        let id = nextId
        nextId += 1
        let body = try RPCCoding.encoder.encode(RequestEnvelope(id: id, method: method, params: params))
        let data: Data = try await withCheckedThrowingContinuation { cont in
            pending[id] = cont
            Task { @MainActor [weak self] in
                do { try await socket.send(.string(String(decoding: body, as: UTF8.self))) }
                catch { self?.resolve(id, .failure(BrainClientError.disconnected)) }
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.callTimeout)
                self?.resolve(id, .failure(BrainClientError.timeout))
            }
        }
        return try RPCCoding.decoder.decode(R.self, from: data)
    }

    // MARK: - Internals

    private func resolve(_ id: Int, _ result: Result<Data, Error>) {
        guard let cont = pending.removeValue(forKey: id) else { return }
        cont.resume(with: result)
    }

    private func failPending() {
        let all = pending
        pending = [:]
        for (_, c) in all { c.resume(throwing: BrainClientError.disconnected) }
    }

    private func teardown() {
        isConnected = false
        readTask?.cancel(); readTask = nil
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        session?.invalidateAndCancel(); session = nil
    }

    /// Drops a socket from a connect() that failed or was superseded, without touching a
    /// newer connection that a concurrent connect() (reconnect after a restart) may have opened.
    private func abandon(_ socket: URLSessionWebSocketTask, _ session: URLSession) {
        if self.socket === socket {
            teardown()
        } else {
            socket.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }
    }

    private func readLoop(_ socket: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await socket.receive()
                handle(message)
            } catch {
                break
            }
        }
        guard self.socket === socket, !explicitClose else { return }
        teardown()
        failPending()
        onDisconnect?()
    }

    private func handle(_ message: URLSessionWebSocketTask.Message) {
        let data: Data
        switch message {
        case .string(let s): data = Data(s.utf8)
        case .data(let d): data = d
        @unknown default: return
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        if let id = obj["id"] as? Int {
            if let err = obj["error"] as? [String: Any] {
                resolve(id, .failure(BrainClientError.rpc(code: err["code"] as? Int ?? -32603,
                                                          message: err["message"] as? String ?? "")))
            } else if let result = obj["result"],
                      let d = try? JSONSerialization.data(withJSONObject: result, options: .fragmentsAllowed) {
                resolve(id, .success(d))
            } else {
                resolve(id, .failure(BrainClientError.rpc(code: -32603, message: "empty response")))
            }
        } else if let method = obj["method"] as? String {
            let params = (obj["params"]).flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed) } ?? Data("{}".utf8)
            if let n = try? BrainNotification.decode(method: method, params: params) { onNotification?(n) }
        }
    }

    private static func isValidHello(_ message: URLSessionWebSocketTask.Message, token: String) -> Bool {
        let data: Data
        switch message {
        case .string(let s): data = Data(s.utf8)
        case .data(let d): data = d
        @unknown default: return false
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              obj["method"] as? String == "session.hello", obj["id"] == nil,
              let params = obj["params"] as? [String: Any],
              let proof = params["proof"] as? String else { return false }
        return proof == BrainToken.helloProof(token: token)
    }

    private static func receiveWithin(_ limit: Duration, _ socket: URLSessionWebSocketTask) async throws -> URLSessionWebSocketTask.Message {
        try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
            group.addTask { try await socket.receive() }
            group.addTask {
                try await Task.sleep(for: limit)
                socket.cancel(with: .goingAway, reason: nil)
                throw BrainClientError.timeout
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
}
