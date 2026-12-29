import Testing
import Foundation
@testable import Orion

@Suite(.serialized) struct BrainContractTests {
    nonisolated static let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    nonisolated static let python = repo.appending(path: "brain/.venv/bin/python")
    nonisolated static var available: Bool { FileManager.default.isExecutableFile(atPath: python.path) }

    @Test(.enabled(if: available)) func clockQuestionRoundTrip() async throws {
        let paths = OrionPaths(home: try makeTempHome(), debug: true); try paths.ensureDirectories()
        let sup = BrainSupervisor(paths: paths, python: Self.python, timeZone: { "America/New_York" })
        let (port, token) = try await sup.start(ollamaURL: URL(string: "http://127.0.0.1:9")!)
        let client = BrainClient(); var got: [BrainNotification] = []
        client.onNotification = { got.append($0) }
        try await client.connect(port: port, token: token)
        let r = try await client.call("chat.send", ChatSendParams(text: "what time is it in tokyo"), as: ChatSendResult.self)
        try await waitUntil(5) { got.contains(.chatDone(requestId: r.requestId, droppedSentences: 0)) }
        #expect(got.contains { if case .chatDelta(r.requestId, let t, _) = $0 { t.contains(" in Tokyo") } else { false } })
        let s = try await client.call("status.get", EmptyParams(), as: StatusResult.self)
        #expect(s.ollama == "down" && s.brainVersion == "0.1.0")
        client.disconnect(); await sup.stop()
        #expect(sup.state == .stopped)
    }
    @Test(.enabled(if: available)) func sessionsRoundTripWithTheRealBrain() async throws {
        let paths = OrionPaths(home: try makeTempHome(), debug: true); try paths.ensureDirectories()
        let sup = BrainSupervisor(paths: paths, python: Self.python, timeZone: { "America/New_York" })
        let (port, token) = try await sup.start(ollamaURL: URL(string: "http://127.0.0.1:9")!)
        let client = BrainClient(); var got: [BrainNotification] = []
        client.onNotification = { got.append($0) }
        try await client.connect(port: port, token: token)
        let made = try await client.call("chat.session.new", EmptyParams(), as: SessionNewResult.self)
        let text = "what time is it in tokyo"
        let r = try await client.call("chat.send", ChatSendParams(text: text, sessionId: made.id), as: ChatSendResult.self)
        try await waitUntil(5) { got.contains(.chatDone(requestId: r.requestId, droppedSentences: 0)) }
        let list = try await client.call("chat.sessions.list", SessionsListParams(limit: 5), as: SessionsListResult.self)
        #expect(list.sessions.first?.id == made.id)
        #expect(list.sessions.first?.title == text)
        let got1 = try await client.call("chat.session.get", SessionGetParams(id: made.id), as: SessionGetResult.self)
        #expect(got1.messages.map(\.role) == ["user", "assistant"])
        await #expect(throws: BrainClientError.rpc(code: -32602, message: "That conversation is gone.")) {
            _ = try await client.call("chat.session.get", SessionGetParams(id: "nope"), as: SessionGetResult.self)
        }
        client.disconnect(); await sup.stop()
    }
    @Test(.enabled(if: available)) func chatSendAcceptsEveryOrigin() async throws {
        let paths = OrionPaths(home: try makeTempHome(), debug: true); try paths.ensureDirectories()
        let sup = BrainSupervisor(paths: paths, python: Self.python, timeZone: { "America/New_York" })
        let (port, token) = try await sup.start(ollamaURL: URL(string: "http://127.0.0.1:9")!)
        let client = BrainClient(); var got: [BrainNotification] = []
        client.onNotification = { got.append($0) }
        try await client.connect(port: port, token: token)
        for origin in [ChatStore.TurnOrigin.typed, .pushToTalk, .wake] {
            let r = try await client.call("chat.send", ChatSendParams(text: "what time is it in tokyo", origin: origin), as: ChatSendResult.self)
            try await waitUntil(5) { got.contains(.chatDone(requestId: r.requestId, droppedSentences: 0)) }
        }
        client.disconnect(); await sup.stop()
    }
    @Test func chatSendCarriesTheWireOrigin() throws {
        func json(_ o: ChatStore.TurnOrigin) throws -> String {
            String(decoding: try RPCCoding.encoder.encode(ChatSendParams(text: "hi", origin: o)), as: UTF8.self)
        }
        #expect(try json(.typed) == #"{"origin":"typed","text":"hi"}"#)
        #expect(try json(.pushToTalk) == #"{"origin":"push_to_talk","text":"hi"}"#)
        #expect(try json(.wake) == #"{"origin":"wake","text":"hi"}"#)
    }
    @Test(.enabled(if: available)) func wrongTokenIsRejected() async throws {
        let paths = OrionPaths(home: try makeTempHome(), debug: true); try paths.ensureDirectories()
        let sup = BrainSupervisor(paths: paths, python: Self.python)
        let (port, _) = try await sup.start(ollamaURL: URL(string: "http://127.0.0.1:9")!)
        await #expect(throws: BrainClientError.handshakeFailed) {
            try await BrainClient().connect(port: port, token: String(repeating: "0", count: 64))
        }
        await sup.stop()
    }
    @Test(.enabled(if: available)) func pendingFactsDecodeFromTheRealBrain() async throws {
        let paths = OrionPaths(home: try makeTempHome(), debug: true); try paths.ensureDirectories()
        let src = paths.importsDir.appending(path: "profile.md")
        try "- [stated] name: Sam\n- [stated] city: Pittsburgh\n".write(to: src, atomically: true, encoding: .utf8)
        let sup = BrainSupervisor(paths: paths, python: Self.python, timeZone: { "America/New_York" })
        let (port, token) = try await sup.start(ollamaURL: URL(string: "http://127.0.0.1:9")!)
        let client = BrainClient(); var got: [BrainNotification] = []
        client.onNotification = { got.append($0) }
        try await client.connect(port: port, token: token)
        let job = try await client.call("import.start", ImportStartParams(path: src.path, kind: .claudeExport), as: ImportStartResult.self)
        try await waitUntil(5) { got.contains(.importDone(jobId: job.jobId, pending: 2)) }
        let list = try await client.call("memory.pending.list", EmptyParams(), as: PendingList.self)
        #expect(list.facts.map(\.text).sorted() == ["city: Pittsburgh", "name: Sam"])
        client.disconnect(); await sup.stop()
    }
    @Test(.enabled(if: available)) func overlappingConnectKeepsTheNewest() async throws {
        let paths = OrionPaths(home: try makeTempHome(), debug: true); try paths.ensureDirectories()
        let sup = BrainSupervisor(paths: paths, python: Self.python)
        let (port, token) = try await sup.start(ollamaURL: URL(string: "http://127.0.0.1:9")!)
        let client = BrainClient()
        let older = Task { try await client.connect(port: port, token: token) }
        await Task.yield()
        try await client.connect(port: port, token: token)
        _ = await older.result
        #expect(client.isConnected)
        let s = try await client.call("status.get", EmptyParams(), as: StatusResult.self)
        #expect(s.brainVersion == "0.1.0")
        client.disconnect(); await sup.stop()
    }
}
