import Foundation

/// Versions and limits shared with the desktop. b-editor/beutl `src/Beutl.RemoteControl/RemoteProtocol.cs` and
/// `docs/remote-control/README.md` are the specification; keep the three in step.
enum RemoteProtocolConstants {
    /// The framing and key exchange. A host that sees another value in a hello rejects it.
    static let wireVersion = 1

    /// The methods carried over the secure channel, agreed on during `initialize`.
    static let protocolVersion = 1
    static let minimumProtocolVersion = 1

    /// Mixed into the transcript and the key derivation.
    static let keyLabel = "beutl-remote/1"

    /// The largest JSON-RPC message, in UTF-8 bytes.
    static let maxMessageBytes = 128 * 1024

    /// The largest relay envelope, in UTF-8 bytes. Above this the relay closes the socket.
    static let maxRelayMessageBytes = 512 * 1024

    static let initializeMethod = "initialize"
    static let cancelRequestMethod = "$/cancelRequest"
}

/// JSON-RPC 2.0 error codes the protocol uses.
enum RemoteErrorCodes {
    static let parseError = -32700
    static let invalidRequest = -32600
    static let methodNotFound = -32601
    static let invalidParams = -32602
    static let internalError = -32603
    /// A method other than initialize arrived before the session was initialized.
    static let notInitialized = -32002
    /// The peers have no protocol version in common.
    static let unsupportedProtocolVersion = -32003
    /// The method needs a capability that was not negotiated.
    static let capabilityNotNegotiated = -32004
    /// The caller cancelled the request.
    static let requestCancelled = -32800
}
