import Foundation
import ShelfCore
import Testing
@testable import ShelfPlatform

/// Runs against the real login Keychain under a service name of its own, cleaned up either side,
/// so it can never disturb a connection the user actually made.
@Suite("SoundCloud credentials in the Keychain", .serialized)
struct SoundCloudKeychainTests {
    private func withKeychain<T>(_ body: (SoundCloudKeychain) throws -> T) throws -> T {
        let keychain = SoundCloudKeychain(service: "Shelf tests — \(UUID().uuidString)")
        defer { try? keychain.disconnect() }
        return try body(keychain)
    }

    @Test func aTokenRoundTrips() throws {
        try withKeychain { keychain in
            #expect(try keychain.loadToken() == nil)
            #expect(!keychain.isConnected())

            try keychain.saveToken(SoundCloudToken(accessToken: "at", refreshToken: "rt"))

            let loaded = try #require(try keychain.loadToken())
            #expect(loaded.accessToken == "at")
            #expect(loaded.refreshToken == "rt")
            #expect(keychain.isConnected())
        }
    }

    /// Refresh tokens are single use, so the replacement has to actually replace.
    @Test func savingAgainReplacesRatherThanDuplicating() throws {
        try withKeychain { keychain in
            try keychain.saveToken(SoundCloudToken(accessToken: "first", refreshToken: "r1"))
            try keychain.saveToken(SoundCloudToken(accessToken: "second", refreshToken: "r2"))

            let loaded = try #require(try keychain.loadToken())
            #expect(loaded.accessToken == "second")
            #expect(loaded.refreshToken == "r2")
        }
    }

    @Test func theRegisteredAppRoundTripsSeparatelyFromTheTokens() throws {
        try withKeychain { keychain in
            try keychain.saveClient(SoundCloudAuth.Client(
                id: "client-1", secret: "shhh", redirectURI: "shelf://cb"))

            let client = try #require(try keychain.loadClient())
            #expect(client.id == "client-1")
            #expect(client.secret == "shhh")
            #expect(client.redirectURI == "shelf://cb")
            // Storing the app does not make Shelf connected.
            #expect(!keychain.isConnected())
        }
    }

    /// Leaving a revoked token behind would make the next launch look connected.
    @Test func disconnectingRemovesBoth() throws {
        try withKeychain { keychain in
            try keychain.saveToken(SoundCloudToken(accessToken: "at"))
            try keychain.saveClient(SoundCloudAuth.Client(
                id: "c", secret: "s", redirectURI: "shelf://cb"))

            try keychain.disconnect()

            #expect(try keychain.loadToken() == nil)
            #expect(try keychain.loadClient() == nil)
            #expect(!keychain.isConnected())
        }
    }

    @Test func disconnectingWhenNothingIsStoredIsNotAnError() throws {
        try withKeychain { keychain in
            try keychain.disconnect()
            try keychain.disconnect()
        }
    }

    /// Two services do not see each other's items, which is what keeps these tests off the real
    /// connection.
    @Test func serviceNamesAreIsolated() throws {
        try withKeychain { mine in
            try mine.saveToken(SoundCloudToken(accessToken: "mine"))
            let other = SoundCloudKeychain(service: "Shelf tests — \(UUID().uuidString)")
            defer { try? other.disconnect() }
            #expect(try other.loadToken() == nil)
        }
    }

    /// Nothing secret belongs in the database or in preferences (DESIGN.md §2).
    @Test func theServiceNameIsRecognisableInKeychainAccess() {
        #expect(SoundCloudKeychain.defaultService.contains("Shelf"))
        #expect(SoundCloudKeychain.defaultService.contains("SoundCloud"))
    }
}
