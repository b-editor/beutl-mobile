import Foundation

/// Where the app signs in and which native OAuth client it uses.
///
/// The app signs in through its own first-party native client (`beutl-mobile` in Beutl Web), with
/// its own private-use redirect URI (RFC 8252 section 7.1). Older installed builds that still use
/// `beutl-desktop` with this redirect URI remain accepted by Beutl Web.
struct BeutlServer: Sendable, Hashable {
    static let clientID = "beutl-mobile"
    static let callbackScheme = "net.beditor.beutl-mobile"
    static let redirectURI = "\(callbackScheme):/oauth2/callback"
    static let scope = "beutl:desktop offline_access"

    /// Beutl Web, such as `https://beutl.beditor.net`, without a trailing slash.
    var origin: URL

    static let production = BeutlServer(origin: URL(string: "https://beutl.beditor.net")!)

    /// The server to use: production, or the `BeutlServerOrigin` user default
    /// (for example `-BeutlServerOrigin http://localhost:3000` as a launch argument) while developing.
    static var current: BeutlServer {
        if let value = UserDefaults.standard.string(forKey: "BeutlServerOrigin"),
            let url = URL(string: value), url.scheme == "https" || url.scheme == "http"
        {
            return BeutlServer(origin: url)
        }
        return .production
    }

    var authorizeEndpoint: URL { url("/api/auth/oauth2/authorize") }
    var tokenEndpoint: URL { url("/api/auth/oauth2/token") }
    var resource: String { url("/api").absoluteString }
    var userEndpoint: URL { url("/api/v3/user") }
    var devicesEndpoint: URL { url("/api/v3/remote/devices") }
    var remoteIceServersEndpoint: URL { url("/api/v3/remote/ice-servers") }

    // Pages for the browser, which Beutl Web shows in the browser's language.
    var privacyPolicyPage: URL { url("/docs/privacy") }
    /// Where the account can be deleted, after signing in there.
    var accountDeletionPage: URL { url("/dashboard/account/personal-data") }

    private func url(_ path: String) -> URL {
        var text = origin.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return URL(string: text + path)!
    }
}
