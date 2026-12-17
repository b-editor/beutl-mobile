import Foundation
import Testing
@testable import BeutlMobile

@MainActor
struct AccountSessionTests {
    private let server = BeutlServer(origin: URL(string: "https://beutl.example")!)

    /// Sign-in tests use software keys: a Secure Enclave key in the simulator goes through `ctkd`, which stalled the
    /// whole test process for about 10 s per key on a freshly booted CI simulator (#12).
    private static func softwareKey() throws -> ProofKey { try ProofKey.create(useSecureEnclave: false) }

    private func signedInStore(expiresAt: Date) throws -> InMemorySecureStore {
        let store = InMemorySecureStore()
        try ProofKey.create(useSecureEnclave: false).save(to: store)
        try TokenStore(store: store).save(Credentials(accessToken: "old", refreshToken: "r1", expiresAt: expiresAt))
        return store
    }

    @Test func restoresTheSavedAccount() throws {
        let session = AccountSession(
            server: server, transport: StubTransport { _ in (500, "") }, store: try signedInStore(expiresAt: .distantFuture))
        #expect(session.state == .signedIn)
        #expect(AccountSession(server: server, transport: StubTransport { _ in (500, "") }, store: InMemorySecureStore()).state == .signedOut)
    }

    @Test func refreshesAnExpiredTokenBeforeTheRequestAndSavesIt() async throws {
        let store = try signedInStore(expiresAt: .distantPast)
        let transport = StubTransport { request in
            if request.url?.path() == "/api/auth/oauth2/token" {
                return (200, #"{"access_token":"new","refresh_token":"r2","token_type":"DPoP","expires_in":900}"#)
            }
            return (200, #"{"devices":[]}"#)
        }
        let session = AccountSession(server: server, transport: transport, store: store)
        let (_, response) = try await session.send(URLRequest(url: server.devicesEndpoint))
        #expect(response.statusCode == 200)
        #expect(transport.requests.map { $0.url?.path() } == ["/api/auth/oauth2/token", "/api/v3/remote/devices"])
        #expect(formFields(transport.requests[0])["refresh_token"] == "r1")
        #expect(transport.requests[1].value(forHTTPHeaderField: "Authorization") == "DPoP new")
        #expect(transport.requests[1].value(forHTTPHeaderField: "DPoP") != nil)
        #expect(TokenStore(store: store).load()?.refreshToken == "r2")
    }

    @Test func signsOutWhenTheRefreshTokenIsRevoked() async throws {
        let store = try signedInStore(expiresAt: .distantPast)
        let session = AccountSession(server: server, transport: StubTransport { _ in
            (400, #"{"error":"invalid_grant"}"#)
        }, store: store)
        await #expect(throws: NativeOAuthError.invalidGrant) { try await session.send(URLRequest(url: server.devicesEndpoint)) }
        #expect(session.state == .signedOut)
        #expect(store.keys.isEmpty)
    }

    @Test func fetchesPreviewIceServersWithAPostAndDecodesThem() async throws {
        let transport = StubTransport { request in
            if request.httpMethod == "POST", request.url?.path() == "/api/v3/remote/ice-servers" {
                return (
                    200,
                    #"{"iceServers":[{"urls":["stun:stun.example:3478"]},{"urls":["turn:relay.example:3478"],"username":"temporary","credential":"secret"}]}"#
                )
            }
            return (500, "")
        }
        let session = AccountSession(
            server: server, transport: transport, store: try signedInStore(expiresAt: .distantFuture))

        let servers = try await session.previewIceServers()

        #expect(servers == [
            RemoteIceServer(urls: ["stun:stun.example:3478"]),
            RemoteIceServer(
                urls: ["turn:relay.example:3478"], username: "temporary", credential: "secret"),
        ])
        #expect(transport.requests.map { $0.url?.path() } == ["/api/v3/remote/ice-servers"])
        #expect(transport.requests[0].httpMethod == "POST")
        #expect(transport.requests[0].value(forHTTPHeaderField: "Authorization") == "DPoP old")
        #expect(transport.requests[0].value(forHTTPHeaderField: "DPoP") != nil)
    }

    @Test func reportsPreviewIceServerFailuresAndEmptyAnswers() async throws {
        let store = try signedInStore(expiresAt: .distantFuture)
        let unavailable = AccountSession(
            server: server, transport: StubTransport { _ in (503, #"{"message":"unavailable"}"#) }, store: store)
        await #expect(throws: NativeOAuthError.server(status: 503)) {
            try await unavailable.previewIceServers()
        }
        let empty = AccountSession(
            server: server, transport: StubTransport { _ in (200, #"{"iceServers":[]}"#) }, store: store)
        await #expect(throws: PreviewIceServersError.empty) {
            try await empty.previewIceServers()
        }
    }

    @Test func signOutRemovesTheTokensAndTheKey() throws {
        let store = try signedInStore(expiresAt: .distantFuture)
        let session = AccountSession(server: server, transport: StubTransport { _ in (500, "") }, store: store)
        session.signOut()
        #expect(session.state == .signedOut)
        #expect(store.keys.isEmpty)
    }

    @Test func signsInThroughTheBrowserCallback() async throws {
        let store = InMemorySecureStore()
        let transport = StubTransport { request in
            if request.url?.path() == "/api/auth/oauth2/token" {
                return (200, #"{"access_token":"a","refresh_token":"r","token_type":"DPoP","expires_in":900}"#)
            }
            return (200, #"{"id":"u","name":"yuto","displayName":"Yuto"}"#)
        }
        let session = AccountSession(server: server, transport: transport, store: store, makeProofKey: Self.softwareKey)
        await session.signIn(deviceName: "iPhone") { url in
            let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value
            return URL(string: "net.beditor.beutl-mobile:/oauth2/callback?code=c&state=\(state ?? "")")!
        }
        #expect(session.state == .signedIn)
        #expect(session.profile?.displayName == "Yuto")
        #expect(store.keys == [TokenStore.key, ProofKey.storeKey])
    }

    @Test func staysSignedOutWithoutAnErrorWhenTheUserCancels() async {
        let session = AccountSession(
            server: server, transport: StubTransport { _ in (500, "") }, store: InMemorySecureStore(),
            makeProofKey: Self.softwareKey)
        await session.signIn(deviceName: "iPhone") { _ in throw CancellationError() }
        #expect(session.state == .signedOut)
        #expect(session.signInError == nil)
    }
}
