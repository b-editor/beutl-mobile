import AuthenticationServices
import Foundation
import Observation

/// The signed-in Beutl account: signs in and out, keeps the tokens fresh and sends authorized requests.
@MainActor
@Observable
final class AccountSession {
    enum State: Equatable {
        case signedOut
        case signingIn
        case signedIn
    }

    struct Profile: Decodable, Equatable, Sendable {
        var name: String
        var displayName: String?
    }

    private(set) var state: State = .signedOut
    private(set) var profile: Profile?
    /// Why the last sign-in failed, for the sign-in screen.
    private(set) var signInError: String?

    let server: BeutlServer
    @ObservationIgnored private let oauth: NativeOAuth
    @ObservationIgnored private let store: any SecureStore
    @ObservationIgnored private let tokens: TokenStore
    @ObservationIgnored private var credentials: Credentials?
    @ObservationIgnored private var key: ProofKey?
    @ObservationIgnored private var refreshing: Task<Credentials, any Error>?
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let makeProofKey: () throws -> ProofKey

    /// - Parameter makeProofKey: creates the key each sign-in binds its tokens to. The app keeps it in the Secure
    ///   Enclave when there is one; tests pass software keys, because a Secure Enclave key in the simulator goes
    ///   through `ctkd`, which can stall the caller for seconds on a freshly booted simulator.
    init(
        server: BeutlServer = .current,
        transport: any HTTPTransport = URLSession.shared,
        store: any SecureStore = KeychainStore(),
        now: @escaping @Sendable () -> Date = { .now },
        makeProofKey: @escaping () throws -> ProofKey = { try ProofKey.create() }
    ) {
        self.server = server
        self.oauth = NativeOAuth(server: server, transport: transport)
        self.store = store
        self.tokens = TokenStore(store: store)
        self.now = now
        self.makeProofKey = makeProofKey
        if let saved = tokens.load(), let key = try? ProofKey.load(from: store) {
            credentials = saved
            self.key = key
            state = .signedIn
        }
    }

    /// Signs in through Beutl Web in a browser sheet. `authenticate` opens the URL and returns the
    /// callback URL; in the app it is SwiftUI's `WebAuthenticationSession`.
    func signIn(deviceName: String, authenticate: (URL) async throws -> URL) async {
        guard state == .signedOut else { return }
        state = .signingIn
        signInError = nil
        do {
            // A new key per sign-in: the server records the device by the key's thumbprint.
            let key = try makeProofKey()
            let authorization = oauth.authorization(key: key, deviceName: deviceName)
            let callback = try await authenticate(authorization.url)
            let code = try oauth.code(from: callback, for: authorization)
            let credentials = try await oauth.exchange(code: code, authorization: authorization, key: key)
            try key.save(to: store)
            try tokens.save(credentials)
            self.key = key
            self.credentials = credentials
            state = .signedIn
            await loadProfile()
        } catch {
            state = .signedOut
            if !Self.isCancellation(error) {
                signInError = String(localized: "Signing in did not finish. Try again.")
            }
        }
    }

    /// Forgets the tokens and the proof key. Without the key the tokens cannot be used again even if
    /// they were copied; the device stays listed in the account on Beutl Web until it is removed there.
    func signOut() {
        refreshing?.cancel()
        refreshing = nil
        credentials = nil
        key = nil
        profile = nil
        try? tokens.clear()
        try? ProofKey.remove(from: store)
        state = .signedOut
    }

    func loadProfile() async {
        guard let (data, response) = try? await send(URLRequest(url: server.userEndpoint)),
            response.statusCode == 200
        else { return }
        profile = try? JSONDecoder().decode(Profile.self, from: data)
    }

    /// STUN and short-lived TURN ICE servers for a relayed preview attempt from Beutl Web. This does not start a
    /// preview session, so it leaves a desktop's Mobile Preview sharing alone.
    func previewIceServers() async throws -> [RemoteIceServer] {
        var request = URLRequest(url: server.remoteIceServersEndpoint)
        request.httpMethod = "POST"
        let (data, response) = try await send(request)
        guard response.statusCode == 200 else { throw NativeOAuthError.server(status: response.statusCode) }
        struct Payload: Decodable { var iceServers: [RemoteIceServer] }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard !payload.iceServers.isEmpty else { throw PreviewIceServersError.empty }
        return payload.iceServers
    }

    /// Sends a request with the account's DPoP-bound access token, refreshing it first when it has
    /// expired and once more when the server turns it down.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var credentials = try await validCredentials()
        var result = try await sendAuthorized(request, credentials)
        if result.1.statusCode == 401 {
            credentials = try await refresh(from: credentials)
            result = try await sendAuthorized(request, credentials)
        }
        return result
    }

    /// Adds the account's DPoP-bound token to a request the app does not send through ``send(_:)``, such as the
    /// remote control relay's WebSocket upgrade. Pass the `https` form of the URL: the proof names it, and it is what
    /// Beutl Web sees for the upgrade.
    func authorize(_ request: URLRequest) async throws -> URLRequest {
        try authorized(request, try await validCredentials())
    }

    private func sendAuthorized(_ request: URLRequest, _ credentials: Credentials) async throws -> (Data, HTTPURLResponse) {
        try await oauth.transport.send(try authorized(request, credentials))
    }

    private func authorized(_ request: URLRequest, _ credentials: Credentials) throws -> URLRequest {
        guard let key, let url = request.url else { throw NativeOAuthError.invalidGrant }
        var request = request
        request.setValue("DPoP \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(
            try key.proof(method: request.httpMethod ?? "GET", url: url, accessToken: credentials.accessToken),
            forHTTPHeaderField: "DPoP")
        return request
    }

    private func validCredentials() async throws -> Credentials {
        guard let credentials else { throw NativeOAuthError.invalidGrant }
        return credentials.isExpired(at: now()) ? try await refresh(from: credentials) : credentials
    }

    /// One refresh at a time: concurrent requests wait for the same one, because the server rotates the refresh token.
    private func refresh(from used: Credentials) async throws -> Credentials {
        if let current = credentials, current.accessToken != used.accessToken { return current }
        if let refreshing { return try await refreshing.value }
        guard let key else { throw NativeOAuthError.invalidGrant }
        let oauth = oauth
        let task = Task { try await oauth.refresh(used, key: key) }
        refreshing = task
        defer { refreshing = nil }
        do {
            let fresh = try await task.value
            // Signed out while refreshing: drop what came back.
            guard state == .signedIn else { throw NativeOAuthError.invalidGrant }
            try tokens.save(fresh)
            credentials = fresh
            return fresh
        } catch NativeOAuthError.invalidGrant {
            signOut()
            throw NativeOAuthError.invalidGrant
        }
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        if let error = error as? NativeOAuthError, error == .cancelled { return true }
        if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin { return true }
        return error is CancellationError
    }
}
