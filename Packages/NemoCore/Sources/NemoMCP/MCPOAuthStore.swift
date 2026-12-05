import Foundation

/// OAuth tokens and client secrets for MCP servers. They live in the secret storage (the Keychain in
/// the app) and nowhere else: not in the server list, not in logs, not in anything the model sees.
public final class MCPOAuthStore: @unchecked Sendable {
    private let storage: any MCPSecretStorage

    public init(storage: any MCPSecretStorage) { self.storage = storage }

    static func credentialsAccount(_ id: UUID) -> String { "mcp-oauth.\(id.uuidString)" }
    static func clientSecretAccount(_ id: UUID) -> String { "mcp-oauth-client.\(id.uuidString)" }

    public func credentials(for id: UUID) -> MCPOAuthCredentials? {
        guard let text = storage.string(for: Self.credentialsAccount(id)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(MCPOAuthCredentials.self, from: Data(text.utf8))
    }

    public func save(_ credentials: MCPOAuthCredentials, for id: UUID) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(credentials) else { return }
        storage.set(String(decoding: data, as: UTF8.self), for: Self.credentialsAccount(id))
    }

    public func clear(for id: UUID) { storage.set(nil, for: Self.credentialsAccount(id)) }

    public func isSignedIn(_ id: UUID) -> Bool { credentials(for: id) != nil }

    /// The secret of a client the user registered by hand, if there is one.
    public func clientSecret(for id: UUID) -> String? { storage.string(for: Self.clientSecretAccount(id)) }

    public func setClientSecret(_ secret: String?, for id: UUID) {
        storage.set(secret, for: Self.clientSecretAccount(id))
    }

    public func removeAll(for id: UUID) {
        clear(for: id)
        setClientSecret(nil, for: id)
    }
}
