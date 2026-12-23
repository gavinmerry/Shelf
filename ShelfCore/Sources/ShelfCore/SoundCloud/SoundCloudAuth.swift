import Foundation

/// SoundCloud's OAuth endpoints and the shape of its authorisation flow (DESIGN.md §8).
///
/// Facts checked against the published API documentation on 2026-12-23. Two of them are not what
/// a reading of "OAuth 2.1 + PKCE" would lead you to expect, and both are load-bearing:
///
/// 1. **The token exchange requires a `client_secret` as well as the PKCE verifier.** A standard
///    OAuth 2.1 public client sends no secret — PKCE exists precisely so it does not have to.
///    SoundCloud requires both, which means Shelf has to hold a secret. For a tool one producer
///    runs on their own Mac that is acceptable (it lives in their Keychain beside the tokens), but
///    it would not be if Shelf were ever distributed.
/// 2. **API requests use `Authorization: OAuth <token>`, not `Bearer`.** A Bearer header is
///    rejected.
///
/// Also worth knowing: access tokens last about an hour, and **refresh tokens are single use** —
/// each refresh returns a new one, so a client that keeps the old one is locked out.
public enum SoundCloudAuth {
    public static let authorizeURL = URL(string: "https://secure.soundcloud.com/authorize")!
    public static let tokenURL = URL(string: "https://secure.soundcloud.com/oauth/token")!
    public static let apiBaseURL = URL(string: "https://api.soundcloud.com")!

    /// The header SoundCloud wants. Not `Bearer`.
    public static func authorizationHeader(accessToken: String) -> String {
        "OAuth \(accessToken)"
    }

    /// What the app was registered with. Supplied by the user: Shelf ships no credentials.
    public struct Client: Sendable, Equatable {
        public var id: String
        public var secret: String
        /// Must match the registration exactly, including case and any trailing slash.
        public var redirectURI: String

        public init(id: String, secret: String, redirectURI: String) {
            self.id = id
            self.secret = secret
            self.redirectURI = redirectURI
        }
    }

    /// Everything one authorisation attempt needs to remember between opening the browser and
    /// receiving the redirect.
    public struct Attempt: Sendable, Equatable {
        public var verifier: String
        public var challenge: String
        /// CSRF nonce. The redirect must come back carrying this exact value.
        public var state: String

        public init(verifier: String, challenge: String, state: String) {
            self.verifier = verifier
            self.challenge = challenge
            self.state = state
        }
    }

    public static func makeAttempt(
        randomBytes: @Sendable (Int) -> [UInt8] = SoundCloudPKCE.secureRandomBytes
    ) -> Attempt {
        let verifier = SoundCloudPKCE.makeVerifier(randomBytes: randomBytes)
        return Attempt(
            verifier: verifier,
            challenge: SoundCloudPKCE.challenge(for: verifier),
            state: SoundCloudPKCE.base64URL(randomBytes(16)))
    }

    /// The URL to open in `ASWebAuthenticationSession`.
    public static func authorizeURL(client: Client, attempt: Attempt) -> URL {
        var components = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: client.id),
            URLQueryItem(name: "redirect_uri", value: client.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "code_challenge", value: attempt.challenge),
            URLQueryItem(name: "code_challenge_method", value: SoundCloudPKCE.challengeMethod),
            URLQueryItem(name: "state", value: attempt.state),
        ]
        return components.url!
    }

    /// Reads the `code` out of the redirect, refusing anything whose `state` does not match.
    ///
    /// The state check is the whole defence against a crafted redirect handing Shelf somebody
    /// else's authorisation code, so a missing state is a failure rather than a shrug.
    public static func code(fromRedirect url: URL, attempt: Attempt) throws -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw SoundCloudAuthError.redirectUnreadable(url.absoluteString)
        }
        let items = components.queryItems ?? []
        if let error = items.first(where: { $0.name == "error" })?.value {
            throw SoundCloudAuthError.deniedByUser(
                reason: items.first { $0.name == "error_description" }?.value ?? error)
        }
        guard let state = items.first(where: { $0.name == "state" })?.value,
              state == attempt.state
        else {
            throw SoundCloudAuthError.stateMismatch
        }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw SoundCloudAuthError.noCodeInRedirect
        }
        return code
    }

    // MARK: - Token requests

    public static func tokenExchangeRequest(
        client: Client,
        attempt: Attempt,
        code: String
    ) -> URLRequest {
        formRequest([
            "grant_type": "authorization_code",
            "client_id": client.id,
            "client_secret": client.secret,
            "redirect_uri": client.redirectURI,
            "code_verifier": attempt.verifier,
            "code": code,
        ])
    }

    public static func refreshRequest(client: Client, refreshToken: String) -> URLRequest {
        formRequest([
            "grant_type": "refresh_token",
            "client_id": client.id,
            "client_secret": client.secret,
            "refresh_token": refreshToken,
        ])
    }

    private static func formRequest(_ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Accept")
        // Sorted so the body is reproducible and a test can assert on it.
        request.httpBody = Data(
            fields.keys.sorted()
                .map { "\($0)=\(formEscape(fields[$0]!))" }
                .joined(separator: "&")
                .utf8)
        return request
    }

    /// `application/x-www-form-urlencoded` escaping, which is not what
    /// `addingPercentEncoding(withAllowedCharacters:)` does by default — `+` in a token would
    /// otherwise survive into the body and be read back as a space.
    static func formEscape(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

/// What came back from the token endpoint.
public struct SoundCloudToken: Codable, Sendable, Equatable {
    public var accessToken: String
    /// Single use: the next refresh must send the one that came back with the last response.
    public var refreshToken: String?
    public var expiresAt: Date?
    public var scope: String?

    public enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case scope
    }

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        scope: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scope = scope
    }

    /// `expires_in` is a duration, so it only becomes an instant relative to when the response
    /// arrived — which the decoder has to be told, since it cannot read a clock itself.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try container.decode(String.self, forKey: .accessToken)
        refreshToken = try container.decodeIfPresent(String.self, forKey: .refreshToken)
        scope = try container.decodeIfPresent(String.self, forKey: .scope)
        let seconds = try container.decodeIfPresent(Double.self, forKey: .expiresIn)
        let receivedAt = decoder.userInfo[.soundCloudReceivedAt] as? Date
        expiresAt = seconds.map { (receivedAt ?? Date()).addingTimeInterval($0) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(accessToken, forKey: .accessToken)
        try container.encodeIfPresent(refreshToken, forKey: .refreshToken)
        try container.encodeIfPresent(scope, forKey: .scope)
    }

    /// Refreshed a little early: a token that expires while a 2 GB upload is in flight fails the
    /// whole upload, and a minute of margin costs nothing.
    public static let refreshMargin: TimeInterval = 60

    public func isExpired(at now: Date) -> Bool {
        guard let expiresAt else { return false }
        return now.addingTimeInterval(Self.refreshMargin) >= expiresAt
    }

    public static func decode(_ data: Data, receivedAt: Date) throws -> SoundCloudToken {
        let decoder = JSONDecoder()
        decoder.userInfo[.soundCloudReceivedAt] = receivedAt
        return try decoder.decode(SoundCloudToken.self, from: data)
    }
}

extension CodingUserInfoKey {
    static let soundCloudReceivedAt = CodingUserInfoKey(rawValue: "shelf.soundcloud.receivedAt")!
}

public enum SoundCloudAuthError: Error, Equatable, Sendable, CustomStringConvertible {
    case redirectUnreadable(String)
    case stateMismatch
    case noCodeInRedirect
    case deniedByUser(reason: String)
    case notConnected

    public var description: String {
        switch self {
        case .redirectUnreadable(let url):
            "SoundCloud sent back something Shelf could not read: \(url)"
        case .stateMismatch:
            "That sign-in did not come from the request Shelf made, so it was refused."
        case .noCodeInRedirect:
            "SoundCloud did not send an authorisation code back."
        case .deniedByUser(let reason):
            "SoundCloud did not authorise Shelf: \(reason)"
        case .notConnected:
            "No SoundCloud account is connected."
        }
    }
}
