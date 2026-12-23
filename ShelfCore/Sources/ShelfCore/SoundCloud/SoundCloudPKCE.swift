import Foundation

/// RFC 7636 PKCE, which SoundCloud's authorisation flow requires (DESIGN.md §8).
///
/// The code verifier is a high-entropy random string; the challenge is the base64url of its
/// SHA-256. Shelf sends the challenge when it opens the browser and the verifier when it redeems
/// the code, so an authorisation code intercepted on the way back is useless without the verifier
/// that never left the machine.
public enum SoundCloudPKCE {
    /// The only method worth using. `plain` sends the verifier itself and defends against nothing.
    public static let challengeMethod = "S256"

    /// RFC 7636 allows 43–128 characters. 32 random bytes base64url-encode to 43, which is the
    /// floor and ample: it is 256 bits of entropy.
    public static let verifierByteCount = 32

    public static func makeVerifier(
        randomBytes: @Sendable (Int) -> [UInt8] = SoundCloudPKCE.secureRandomBytes
    ) -> String {
        base64URL(randomBytes(verifierByteCount))
    }

    public static func challenge(for verifier: String) -> String {
        var hasher = SHA256Hasher()
        hasher.update(Data(verifier.utf8))
        return base64URL(hasher.finalize())
    }

    /// base64url without padding, per RFC 7636 §4.2: `+` → `-`, `/` → `_`, no `=`.
    ///
    /// The padding matters — a trailing `=` is not valid in a query parameter without escaping,
    /// and SoundCloud compares the challenge as a string.
    public static func base64URL(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Injected everywhere it is used so tests are deterministic.
    ///
    /// `SystemRandomNumberGenerator` is documented as cryptographically secure on Apple platforms
    /// and is portable, unlike `SecRandomCopyBytes` which would pull Security into this target.
    public static let secureRandomBytes: @Sendable (Int) -> [UInt8] = { count in
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
    }
}
