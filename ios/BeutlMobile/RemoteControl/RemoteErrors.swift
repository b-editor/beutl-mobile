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

/// The desktop did not answer a request before its deadline. The request was cancelled; trying again is safe for
/// reads and may repeat a side effect for actions.
struct RemoteRequestTimeoutError: Error, Equatable, Sendable, LocalizedError {
    let method: String

    var errorDescription: String? {
        String(localized: "The desktop didn’t respond in time. Try again.")
    }
}
