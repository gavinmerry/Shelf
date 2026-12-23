import Foundation
import Security
import ShelfCore

/// SoundCloud credentials in the login Keychain (DESIGN.md §2: "Secrets go in the Keychain, never
/// in the database or preferences").
///
/// Both the tokens *and* the client secret live here. The secret is in the Keychain rather than
/// the database because SoundCloud's token exchange requires one even with PKCE (§8), so Shelf
/// holds a credential it would rather not have — the least it can do is keep it where the user's
/// other passwords are, rather than in a readable SQLite file.
///
/// This is `ShelfPlatform` rather than `ShelfCore` because `Security` is a Darwin framework.
public struct SoundCloudKeychain: Sendable {
    /// Appears in Keychain Access, so it is written for a human who finds it there.
    public static let defaultService = "Shelf — SoundCloud"

    public enum Item: String, Sendable, CaseIterable {
        case tokens
        case client

        var account: String {
            switch self {
            case .tokens: "oauth-tokens"
            case .client: "api-client"
            }
        }
    }

    public let service: String

    public init(service: String = SoundCloudKeychain.defaultService) {
        self.service = service
    }

    // MARK: - Tokens

    public func saveToken(_ token: SoundCloudToken) throws {
        try save(try JSONEncoder().encode(token), item: .tokens)
    }

    /// `expires_in` is a duration, not an instant, so a token read back from the Keychain has no
    /// expiry of its own — the caller supplies when it was stored. Shelf treats a restored token
    /// as expiring immediately and refreshes on first use, which costs one request and avoids
    /// guessing.
    public func loadToken() throws -> SoundCloudToken? {
        guard let data = try load(item: .tokens) else { return nil }
        return try JSONDecoder().decode(SoundCloudToken.self, from: data)
    }

    // MARK: - The registered app

    public func saveClient(_ client: SoundCloudAuth.Client) throws {
        try save(try JSONEncoder().encode(StoredClient(client)), item: .client)
    }

    public func loadClient() throws -> SoundCloudAuth.Client? {
        guard let data = try load(item: .client) else { return nil }
        return try JSONDecoder().decode(StoredClient.self, from: data).client
    }

    /// Disconnecting removes both: §8 says disconnect, and leaving a revoked token behind would
    /// make the next launch look connected.
    public func disconnect() throws {
        for item in Item.allCases { try remove(item: item) }
    }

    public func isConnected() -> Bool {
        ((try? load(item: .tokens)) ?? nil) != nil
    }

    // MARK: - The Keychain itself

    private func query(_ item: Item) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: item.account,
        ]
    }

    private func save(_ data: Data, item: Item) throws {
        var attributes = query(item)
        // Not synchronised to iCloud, and readable only when the Mac is unlocked: this is a
        // credential for one machine, and Shelf runs in the menu bar where a locked screen is the
        // normal state.
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(attributes as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return }
        if status == errSecItemNotFound {
            attributes[kSecValueData as String] = data
            let added = SecItemAdd(attributes as CFDictionary, nil)
            guard added == errSecSuccess else {
                throw SoundCloudKeychainError.couldNotSave(status: added)
            }
            return
        }
        throw SoundCloudKeychainError.couldNotSave(status: status)
    }

    private func load(item: Item) throws -> Data? {
        var attributes = query(item)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw SoundCloudKeychainError.couldNotRead(status: status)
        }
        return result as? Data
    }

    private func remove(item: Item) throws {
        let status = SecItemDelete(query(item) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SoundCloudKeychainError.couldNotRemove(status: status)
        }
    }

    /// `SoundCloudAuth.Client` is not `Codable` — it lives in the portable target and has no
    /// business knowing it gets stored — so the encoding lives here.
    private struct StoredClient: Codable {
        var id: String
        var secret: String
        var redirectURI: String

        init(_ client: SoundCloudAuth.Client) {
            id = client.id
            secret = client.secret
            redirectURI = client.redirectURI
        }

        var client: SoundCloudAuth.Client {
            SoundCloudAuth.Client(id: id, secret: secret, redirectURI: redirectURI)
        }
    }
}

public enum SoundCloudKeychainError: Error, Equatable, Sendable, CustomStringConvertible {
    case couldNotSave(status: OSStatus)
    case couldNotRead(status: OSStatus)
    case couldNotRemove(status: OSStatus)

    public var description: String {
        switch self {
        case .couldNotSave(let status):
            "Shelf could not save to the Keychain (\(status))"
        case .couldNotRead(let status):
            "Shelf could not read from the Keychain (\(status))"
        case .couldNotRemove(let status):
            "Shelf could not remove the Keychain item (\(status))"
        }
    }
}
