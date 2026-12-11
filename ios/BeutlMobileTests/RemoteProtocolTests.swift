import Foundation
import Testing
@testable import BeutlMobile

/// Checks the generated protocol types against messages written as in
/// docs/remote-control/README.md in b-editor/beutl.
struct RemoteProtocolTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    @Test func decodesASealedFrame() throws {
        let frame = try decode(RemoteFrame.self, #"{ "type": "sealed", "counter": 0, "data": "AAEC" }"#)
        #expect(frame == .sealed(RemoteSealedFrame(counter: 0, data: "AAEC")))
    }

    @Test func decodesARejectFrameWithItsReason() throws {
        let frame = try decode(RemoteFrame.self, #"{ "type": "reject", "reason": "approval-required" }"#)
        #expect(frame == .reject(RemoteRejectFrame(reason: .approvalRequired)))
    }

    @Test func decodesAnOpenMessageWithAndWithoutResume() throws {
        let resume = try decode(
            RemoteSessionMessage.self, #"{ "type": "open", "resume": { "session": "abc", "received": 41 } }"#)
        #expect(resume == .open(RemoteOpenMessage(resume: RemoteResume(session: "abc", received: 41))))

        let fresh = try decode(RemoteSessionMessage.self, #"{ "type": "open" }"#)
        #expect(fresh == .open(RemoteOpenMessage()))
    }

    @Test func decodesADataMessageWithAJsonRpcBody() throws {
        let message = try decode(
            RemoteSessionMessage.self,
            #"{ "type": "message", "seq": 42, "ack": 17, "body": { "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": null } }"#)
        guard case .message(let data) = message else {
            Issue.record("Expected a data message, got \(message)")
            return
        }
        #expect(data.seq == 42)
        #expect(data.ack == 17)
        #expect(data.body == .object([
            "jsonrpc": .string("2.0"),
            "id": .integer(1),
            "method": .string("initialize"),
            "params": .null,
        ]))
    }

    @Test func roundTripsInitializeParams() throws {
        let params = RemoteInitializeParams(
            protocolVersion: 1,
            minProtocolVersion: 1,
            capabilities: ["preview"],
            client: RemotePeerInfo(name: "Beutl for iOS", version: "0.1.0"))
        let decoded = try JSONDecoder().decode(RemoteInitializeParams.self, from: JSONEncoder().encode(params))
        #expect(decoded == params)
    }

    @Test func writesTheTypeOfAMessage() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = try encoder.encode(RemoteSessionMessage.ack(RemoteAckMessage(ack: 3)))
        #expect(String(decoding: json, as: UTF8.self) == #"{"ack":3,"type":"ack"}"#)
    }

    @Test func rejectsAnUnknownType() {
        #expect(throws: ProtocolTypeMismatch.self) {
            try decode(RemoteSessionMessage.self, #"{ "type": "hello" }"#)
        }
    }
}
