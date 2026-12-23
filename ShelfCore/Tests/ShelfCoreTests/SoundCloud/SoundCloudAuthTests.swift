import Foundation
import Testing
@testable import ShelfCore

@Suite("PKCE")
struct SoundCloudPKCETests {
    /// RFC 7636 Appendix B's worked example. If this drifts, every authorisation fails with an
    /// error SoundCloud will describe only as "invalid grant".
    @Test func theRFCWorkedExampleMatches() {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        #expect(SoundCloudPKCE.challenge(for: verifier)
            == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func theChallengeIsBase64URLWithNoPadding() {
        let challenge = SoundCloudPKCE.challenge(for: "anything at all")
        #expect(!challenge.contains("+"))
        #expect(!challenge.contains("/"))
        #expect(!challenge.contains("="))
        // SHA-256 is 32 bytes, which is 43 base64url characters unpadded.
        #expect(challenge.count == 43)
    }

    @Test func theVerifierIsLongEnoughForTheRFC() {
        let verifier = SoundCloudPKCE.makeVerifier()
        #expect(verifier.count >= 43)
        #expect(verifier.count <= 128)
        #expect(!verifier.contains("="))
    }

    @Test func twoVerifiersDiffer() {
        #expect(SoundCloudPKCE.makeVerifier() != SoundCloudPKCE.makeVerifier())
    }

    @Test func theMethodIsS256NotPlain() {
        #expect(SoundCloudPKCE.challengeMethod == "S256")
    }
}

@Suite("SoundCloud authorisation")
struct SoundCloudAuthTests {
    private let client = SoundCloudAuth.Client(
        id: "client-123",
        secret: "shhh",
        redirectURI: "shelf://soundcloud-callback")

    /// Deterministic bytes, so the attempt is reproducible.
    private func attempt() -> SoundCloudAuth.Attempt {
        SoundCloudAuth.makeAttempt(randomBytes: { count in
            (0..<count).map { UInt8($0 % 251) }
        })
    }

    @Test func theAuthorizeURLCarriesEverythingTheFlowNeeds() throws {
        let attempt = attempt()
        let url = SoundCloudAuth.authorizeURL(client: client, attempt: attempt)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })

        #expect(url.host == "secure.soundcloud.com")
        #expect(url.path == "/authorize")
        #expect(values["client_id"] == "client-123")
        #expect(values["redirect_uri"] == "shelf://soundcloud-callback")
        #expect(values["response_type"] == "code")
        #expect(values["code_challenge"] == attempt.challenge)
        #expect(values["code_challenge_method"] == "S256")
        #expect(values["state"] == attempt.state)
        // The verifier must never leave the machine at this stage — that is the whole of PKCE.
        #expect(!url.absoluteString.contains(attempt.verifier))
    }

    @Test func aGoodRedirectYieldsTheCode() throws {
        let attempt = attempt()
        let url = URL(string: "shelf://soundcloud-callback?code=abc123&state=\(attempt.state)")!
        #expect(try SoundCloudAuth.code(fromRedirect: url, attempt: attempt) == "abc123")
    }

    /// The state check is the only defence against a crafted redirect handing Shelf somebody
    /// else's authorisation code.
    @Test func aRedirectWithTheWrongStateIsRefused() {
        let attempt = attempt()
        let url = URL(string: "shelf://soundcloud-callback?code=abc123&state=not-ours")!
        #expect(throws: SoundCloudAuthError.stateMismatch) {
            try SoundCloudAuth.code(fromRedirect: url, attempt: attempt)
        }
    }

    @Test func aRedirectWithNoStateIsRefusedRatherThanShruggedAt() {
        let attempt = attempt()
        let url = URL(string: "shelf://soundcloud-callback?code=abc123")!
        #expect(throws: SoundCloudAuthError.stateMismatch) {
            try SoundCloudAuth.code(fromRedirect: url, attempt: attempt)
        }
    }

    @Test func aRedirectWithNoCodeSaysSo() {
        let attempt = attempt()
        let url = URL(string: "shelf://soundcloud-callback?state=\(attempt.state)")!
        #expect(throws: SoundCloudAuthError.noCodeInRedirect) {
            try SoundCloudAuth.code(fromRedirect: url, attempt: attempt)
        }
    }

    @Test func aDeniedAuthorisationCarriesItsReason() {
        let attempt = attempt()
        let url = URL(string:
            "shelf://soundcloud-callback?error=access_denied&error_description=User%20said%20no")!
        #expect(throws: SoundCloudAuthError.deniedByUser(reason: "User said no")) {
            try SoundCloudAuth.code(fromRedirect: url, attempt: attempt)
        }
    }

    // MARK: - Token requests

    /// SoundCloud requires a client secret *as well as* the PKCE verifier, which a standard
    /// OAuth 2.1 public client would not send. Pinned because it is surprising.
    @Test func theTokenExchangeSendsBothTheSecretAndTheVerifier() throws {
        let attempt = attempt()
        let request = SoundCloudAuth.tokenExchangeRequest(
            client: client, attempt: attempt, code: "abc123")
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)

        #expect(request.httpMethod == "POST")
        #expect(request.url == SoundCloudAuth.tokenURL)
        #expect(request.value(forHTTPHeaderField: "Content-Type")
            == "application/x-www-form-urlencoded")
        #expect(body.contains("grant_type=authorization_code"))
        #expect(body.contains("client_secret=shhh"))
        #expect(body.contains("code_verifier=\(attempt.verifier)"))
        #expect(body.contains("code=abc123"))
    }

    @Test func theRefreshRequestSendsTheRefreshToken() throws {
        let request = SoundCloudAuth.refreshRequest(client: client, refreshToken: "refresh-me")
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(body.contains("grant_type=refresh_token"))
        #expect(body.contains("refresh_token=refresh-me"))
    }

    /// A `+` in a token survives into the body as a literal `+` only if it is escaped; otherwise
    /// the server reads it as a space and the grant fails.
    @Test func formValuesAreEscapedForFormEncodingNotForURLs() {
        #expect(SoundCloudAuth.formEscape("a+b") == "a%2Bb")
        #expect(SoundCloudAuth.formEscape("a b") == "a%20b")
        #expect(SoundCloudAuth.formEscape("a&b=c") == "a%26b%3Dc")
        #expect(SoundCloudAuth.formEscape("shelf://x") == "shelf%3A%2F%2Fx")
    }

    @Test func apiRequestsUseTheOAuthSchemeNotBearer() {
        #expect(SoundCloudAuth.authorizationHeader(accessToken: "tok") == "OAuth tok")
    }

    // MARK: - The token

    @Test func aTokenResponseDecodesWithAnExpiryRelativeToWhenItArrived() throws {
        let json = Data("""
            {"access_token":"at","refresh_token":"rt","expires_in":3600,"scope":"non-expiring"}
            """.utf8)
        let received = Date(timeIntervalSince1970: 1_000)
        let token = try SoundCloudToken.decode(json, receivedAt: received)

        #expect(token.accessToken == "at")
        #expect(token.refreshToken == "rt")
        #expect(token.expiresAt == received.addingTimeInterval(3_600))
        #expect(token.scope == "non-expiring")
    }

    @Test func aTokenWithNoExpiryNeverLooksExpired() throws {
        let token = try SoundCloudToken.decode(
            Data("{\"access_token\":\"at\"}".utf8),
            receivedAt: Date(timeIntervalSince1970: 0))
        #expect(token.expiresAt == nil)
        #expect(!token.isExpired(at: Date(timeIntervalSince1970: 9_999_999)))
    }

    /// Refreshed early on purpose: a token that expires during a 2 GB upload fails the upload.
    @Test func aTokenIsConsideredExpiredSlightlyBeforeItReallyIs() throws {
        let received = Date(timeIntervalSince1970: 1_000)
        let token = try SoundCloudToken.decode(
            Data("{\"access_token\":\"at\",\"expires_in\":3600}".utf8), receivedAt: received)
        let expiry = received.addingTimeInterval(3_600)

        #expect(!token.isExpired(at: expiry.addingTimeInterval(-SoundCloudToken.refreshMargin - 1)))
        #expect(token.isExpired(at: expiry.addingTimeInterval(-SoundCloudToken.refreshMargin + 1)))
        #expect(token.isExpired(at: expiry))
    }
}
