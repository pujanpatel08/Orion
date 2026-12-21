import Testing
import Foundation
@testable import Orion

@Suite struct RPCTypesTests {
    @Test func wireNames() throws {
        func s<T: Encodable>(_ x: T) throws -> String { String(decoding: try RPCCoding.encoder.encode(x), as: UTF8.self) }
        #expect(try s(ChatCancelParams(requestId: "r")) == #"{"request_id":"r"}"#)
        #expect(try s(ImportStartParams(path: "/p", kind: .aboutMe)) == #"{"kind":"about_me","path":"/p"}"#)
        #expect(try s(Decision(id: "a", action: .drop, text: nil)) == #"{"action":"drop","id":"a"}"#)
    }
    @Test func decodesNotificationsAndFacts() throws {
        #expect(try BrainNotification.decode(method: "chat.done", params: Data(#"{"request_id":"r","dropped_sentences":1}"#.utf8)) == .chatDone(requestId: "r", droppedSentences: 1))
        #expect(try BrainNotification.decode(method: "status.changed", params: Data(#"{"ollama":"ready","resident_gb":7.13}"#.utf8)) == .statusChanged(ollama: "ready", residentGb: 7.13))
        #expect(try BrainNotification.decode(method: "import.progress", params: Data(#"{"job_id":"j","done":1,"total":3}"#.utf8)) == .importProgress(jobId: "j", done: 1, total: 3))
        let f = try RPCCoding.decoder.decode(Fact.self, from: Data(#"{"id":"a","category":"preference","text":"t","evidence":"e","confidence":0.9,"sensitive":false,"warning":null,"default_keep":true,"origin":"import:about_me","source":"about.md","valid_from":null}"#.utf8))
        #expect(f.defaultKeep && f.validFrom == nil)
        #expect(try BrainNotification.decode(method: "import.error", params: Data(#"{"job_id":"j","message":"m"}"#.utf8)) == .importError(jobId: "j", message: "m"))
    }
    @Test func chatSendOmitsNilSessionId() throws {
        #expect(String(decoding: try RPCCoding.encoder.encode(ChatSendParams(text: "hi")), as: UTF8.self) == #"{"origin":"typed","text":"hi"}"#)
    }
    @Test func sessionsListDecodes() throws {
        let r = try RPCCoding.decoder.decode(SessionsListResult.self, from: Data(#"{"sessions":[{"id":"a","started_at":"s","last_activity_at":"l","title":"t"}]}"#.utf8))
        #expect(r.sessions.first?.lastActivityAt == "l")
    }
}
