import CryptoKit
import Foundation

/// One sign-in attempt: the browser URL and what the app must keep to finish it.
struct NativeAuthorization: Sendable {
    var url: URL
    var state: String
    var verifier: String
}

enum NativeOAuthError: Error, Equatable {
    /// The user closed the sign-in sheet or denied the device on the consent page.
    case cancelled
    /// The callback did not belong to this attempt or carried no code.
    case invalidCallback
    /// The server's answer to a token request was not a DPoP token response.
    case invalidTokenResponse
    /// The refresh token was revoked or expired; the user has to sign in again.
    case invalidGrant
    case server(status: Int)
}

/// The native OAuth flow of Beutl Web, as Beutl on the desktop runs it: an authorization code with
/// PKCE (S256), tokens bound to ``ProofKey`` through DPoP, and refresh tokens.
struct NativeOAuth: Sendable {
    var server: BeutlServer
    var transport: any HTTPTransport

    static func randomToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }).base64URLEncoded
    }

    func authorization(
        key: ProofKey, deviceName: String, state: String = randomToken(), verifier: String = randomToken()
    ) -> NativeAuthorization {
        var components = URLComponents(url: server.authorizeEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: BeutlServer.clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: BeutlServer.redirectURI),
            URLQueryItem(name: "scope", value: BeutlServer.scope),
            URLQueryItem(name: "resource", value: server.resource),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "dpop_jkt", value: key.thumbprint),
            URLQueryItem(name: "device_name", value: Self.deviceName(deviceName)),
        ]
        // URLComponents leaves "+" alone in queries, which servers read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return NativeAuthorization(url: components.url!, state: state, verifier: verifier)
    }

    /// The name Beutl Web accepts for a device: no control characters, at most 80 characters, not blank.
    static func deviceName(_ name: String) -> String {
        let cleaned = String(String.UnicodeScalarView(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }).prefix(80))
        return cleaned.trimmingCharacters(in: .whitespaces).isEmpty ? "iPhone" : cleaned
    }

    /// The authorization code from the redirect, after checking it answers `authorization`.
    func code(from callback: URL, for authorization: NativeAuthorization) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard callback.scheme == BeutlServer.callbackScheme, value("state") == authorization.state else {
            throw NativeOAuthError.invalidCallback
        }
        if value("error") == "access_denied" { throw NativeOAuthError.cancelled }
        guard let code = value("code"), !code.isEmpty else { throw NativeOAuthError.invalidCallback }
        return code
    }

    func exchange(code: String, authorization: NativeAuthorization, key: ProofKey) async throws -> Credentials {
        try await token(key: key, form: [
            ("grant_type", "authorization_code"),
            ("client_id", BeutlServer.clientID),
            ("redirect_uri", BeutlServer.redirectURI),
            ("code", code),
            ("code_verifier", authorization.verifier),
        ])
    }

    func refresh(_ credentials: Credentials, key: ProofKey) async throws -> Credentials {
        try await token(key: key, form: [
            ("grant_type", "refresh_token"),
            ("client_id", BeutlServer.clientID),
            ("refresh_token", credentials.refreshToken),
        ])
    }

    private func token(key: ProofKey, form: [(String, String)], now: Date = .now) async throws -> Credentials {
        var request = URLRequest(url: server.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(try key.proof(method: "POST", url: server.tokenEndpoint), forHTTPHeaderField: "DPoP")
        request.httpBody = Data(Self.formEncode(form).utf8)
        let (data, response) = try await transport.send(request)

        guard response.statusCode == 200 else {
            if response.statusCode == 400,
                let error = try? JSONDecoder().decode(TokenError.self, from: data), error.error == "invalid_grant"
            {
                throw NativeOAuthError.invalidGrant
            }
            throw NativeOAuthError.server(status: response.statusCode)
        }
        guard let body = try? JSONDecoder().decode(TokenResponse.self, from: data),
            body.token_type.caseInsensitiveCompare("DPoP") == .orderedSame,
            !body.access_token.isEmpty, !body.refresh_token.isEmpty,
            body.expires_in.isFinite, body.expires_in > 0, body.expires_in <= 86_400
        else { throw NativeOAuthError.invalidTokenResponse }
        return Credentials(
            accessToken: body.access_token,
            refreshToken: body.refresh_token,
            // Refresh a little early so a request does not reach the server with a token about to expire.
            expiresAt: now.addingTimeInterval(max(0, body.expires_in - 30)))
    }

    static func formEncode(_ form: [(String, String)]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return form.map { name, value in
            "\(name.addingPercentEncoding(withAllowedCharacters: allowed)!)=\(value.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&")
    }

    private struct TokenResponse: Decodable {
        var access_token: String
        var refresh_token: String
        var token_type: String
        var expires_in: Double
    }

    private struct TokenError: Decodable {
        var error: String
    }
}
