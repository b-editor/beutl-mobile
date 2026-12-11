import Foundation

extension Data {
    /// Unpadded base64url (RFC 4648 section 5), as JOSE and the remote control protocol write it.
    var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
