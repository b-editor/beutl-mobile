import Foundation

/// The other side broke the protocol: a malformed or unexpected frame, a frame that failed to open, or a sequence
/// gap. The transport it arrived on is closed; the session resumes on the next one.
struct RemoteProtocolError: Error, Equatable, Sendable, CustomStringConvertible {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var description: String { message }
}

/// The host answered the hello with `reject`. `approvalRequired` means the desktop is asking its user; try again
/// later.
struct RemoteRejectedError: Error, Equatable, Sendable {
    let reason: RemoteRejectReason
}

/// The peer answered a request with a JSON-RPC error.
struct RemoteRPCError: Error, Equatable, Sendable {
    let code: Int
    let message: String
    let data: JSONValue?

    init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }
}

/// A message would exceed `RemoteProtocolConstants.maxMessageBytes`. Nothing was sent.
struct RemoteMessageTooLargeError: Error, Equatable, Sendable {
    let size: Int
}

/// The session ended before a response arrived. The request may or may not have run on the host.
struct RemoteSessionClosedError: Error, Equatable, Sendable {
    let reason: String?
}

/// The transport closed before the operation finished.
struct RemoteTransportClosedError: Error, Equatable, Sendable {}
