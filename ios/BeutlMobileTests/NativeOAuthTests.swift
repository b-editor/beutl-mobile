import CryptoKit
import Foundation
import Testing
@testable import BeutlMobile

struct NativeOAuthTests {
    private let server = BeutlServer(origin: URL(string: "https://beutl.example")!)
    private let key = try! ProofKey.software(rawRepresentation: Data(repeating: 7, count: 32))

    private func query(_ url: URL) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
    }

    @Test func buildsTheAuthorizationRequestTheDesktopSends() {
        let oauth = NativeOAuth(server: server, transport: StubTransport { _ in (500, "") })
        let authorization = oauth.authorization(key: key, deviceName: "Yuto's\niPhone", state: "s", verifier: "v")
        #expect(authorization.url.absoluteString.hasPrefix("https://beutl.example/api/auth/oauth2/authorize?"))
        let items = query(authorization.url)
        #expect(items["client_id"] == "beutl-desktop")
        #expect(items["redirect_uri"] == "net.beditor.beutl-mobile:/oauth2/callback")
        #expect(items["scope"] == "beutl:desktop offline_access")
        #expect(items["resource"] == "https://beutl.example/api")
        #expect(items["prompt"] == "consent")
        #expect(items["code_challenge_method"] == "S256")
        #expect(items["code_challenge"] == Data(SHA256.hash(data: Data("v".utf8))).base64URLEncoded)
        #expect(items["dpop_jkt"] == key.thumbprint)
        #expect(items["device_name"] == "Yuto'siPhone")
    }

    @Test func limitsTheDeviceNameAsTheServerDoes() {
        #expect(NativeOAuth.deviceName(String(repeating: "a", count: 100)).count == 80)
        #expect(NativeOAuth.deviceName(" \u{7} ") == "iPhone")
    }

    @Test func acceptsOnlyTheCallbackOfThisAttempt() throws {
        let oauth = NativeOAuth(server: server, transport: StubTransport { _ in (500, "") })
        let authorization = NativeAuthorization(url: server.authorizeEndpoint, state: "abc", verifier: "v")
        let code = try oauth.code(
            from: URL(string: "net.beditor.beutl-mobile:/oauth2/callback?code=xyz&state=abc")!, for: authorization)
        #expect(code == "xyz")
        #expect(throws: NativeOAuthError.invalidCallback) {
            try oauth.code(from: URL(string: "net.beditor.beutl-mobile:/oauth2/callback?code=xyz&state=other")!, for: authorization)
        }
        #expect(throws: NativeOAuthError.cancelled) {
            try oauth.code(from: URL(string: "net.beditor.beutl-mobile:/oauth2/callback?error=access_denied&state=abc")!, for: authorization)
        }
    }

    @Test func exchangesTheCodeWithAProofAndTheVerifier() async throws {
        let transport = StubTransport { _ in
            (200, #"{"access_token":"a","refresh_token":"r","token_type":"DPoP","expires_in":900}"#)
        }
        let oauth = NativeOAuth(server: server, transport: transport)
        let authorization = NativeAuthorization(url: server.authorizeEndpoint, state: "s", verifier: "verifier")
        let before = Date.now
        let credentials = try await oauth.exchange(code: "c", authorization: authorization, key: key)
        #expect(credentials.accessToken == "a")
        #expect(credentials.refreshToken == "r")
        #expect(credentials.expiresAt > before.addingTimeInterval(860))
        #expect(credentials.expiresAt < before.addingTimeInterval(900))

        let request = try #require(transport.requests.first)
        #expect(request.url == URL(string: "https://beutl.example/api/auth/oauth2/token"))
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "DPoP") != nil)
        let form = formFields(request)
        #expect(form["grant_type"] == "authorization_code")
        #expect(form["code_verifier"] == "verifier")
        #expect(form["redirect_uri"] == "net.beditor.beutl-mobile:/oauth2/callback")
    }

    @Test func rejectsABearerTokenResponse() async {
        let oauth = NativeOAuth(server: server, transport: StubTransport { _ in
            (200, #"{"access_token":"a","refresh_token":"r","token_type":"Bearer","expires_in":900}"#)
        })
        let credentials = Credentials(accessToken: "a", refreshToken: "r", expiresAt: .distantPast)
        await #expect(throws: NativeOAuthError.invalidTokenResponse) { try await oauth.refresh(credentials, key: key) }
    }

    @Test func reportsARevokedRefreshToken() async {
        let oauth = NativeOAuth(server: server, transport: StubTransport { _ in
            (400, #"{"error":"invalid_grant","error_description":"invalid refresh token"}"#)
        })
        let credentials = Credentials(accessToken: "a", refreshToken: "r", expiresAt: .distantPast)
        await #expect(throws: NativeOAuthError.invalidGrant) { try await oauth.refresh(credentials, key: key) }
    }

    @Test func signsAVerifiableProofForTheResource() throws {
        let url = URL(string: "https://beutl.example/api/v3/remote/devices?x=1#f")!
        let proof = try key.proof(
            method: "GET", url: url, accessToken: "token", now: Date(timeIntervalSince1970: 1_000), id: UUID())
        let parts = proof.split(separator: ".").map(String.init)
        #expect(parts.count == 3)
        func decode(_ part: String) throws -> [String: Any] {
            var base64 = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
            return try JSONSerialization.jsonObject(with: Data(base64Encoded: base64)!) as! [String: Any]
        }
        let header = try decode(parts[0])
        #expect(header["typ"] as? String == "dpop+jwt")
        #expect(header["alg"] as? String == "ES256")
        let claims = try decode(parts[1])
        #expect(claims["htm"] as? String == "GET")
        #expect(claims["htu"] as? String == "https://beutl.example/api/v3/remote/devices")
        #expect(claims["iat"] as? Int == 1_000)
        #expect(claims["ath"] as? String == Data(SHA256.hash(data: Data("token".utf8))).base64URLEncoded)

        var signature = parts[2].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        signature += String(repeating: "=", count: (4 - signature.count % 4) % 4)
        let ecdsa = try P256.Signing.ECDSASignature(rawRepresentation: Data(base64Encoded: signature)!)
        #expect(key.publicKey.isValidSignature(ecdsa, for: Data("\(parts[0]).\(parts[1])".utf8)))
    }
}
