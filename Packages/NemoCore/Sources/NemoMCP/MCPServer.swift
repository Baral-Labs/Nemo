import Foundation
import NemoCore

/// How to reach one MCP server.
public struct MCPServerConfig: Codable, Sendable, Identifiable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// A local program Nemo launches and talks to over its stdin and stdout.
        case stdio
        /// A remote server over HTTP, using the streamable-HTTP transport.
        case http
    }

    public var id: UUID
    public var name: String
    public var kind: Kind
    public var isEnabled: Bool

    /// stdio: the executable to run, and its arguments.
    public var command: String
    public var arguments: [String]
    /// Extra environment variables. Secret values live in the Keychain, not here; see `secretKeys`.
    public var environment: [String: String]
    /// Names in `environment` whose values are held in the Keychain instead of the config file.
    public var secretKeys: [String]
    /// The working directory for a stdio server. Empty means the user's home directory.
    public var workingDirectory: String

    /// http: the endpoint, and any extra headers.
    public var url: String
    public var headers: [String: String]

    /// Tools the user has turned off for this server, by their MCP name.
    public var disabledTools: [String]
    /// Tools the user accepts as read-only despite the server not saying so.
    public var readOnlyTools: [String]
    public var createdAt: Date

    /// http: a client ID registered by hand with the server's authorization server, for servers that
    /// don't offer dynamic client registration. The matching secret, if any, is in the Keychain.
    public var oauthClientID: String?
    /// http: scopes to request instead of the ones the server advertises.
    public var oauthScopes: String?
    /// http: a fixed loopback port for the OAuth redirect, for authorization servers that only accept
    /// a redirect URL registered in advance.
    public var oauthRedirectPort: Int?
    /// The catalog entry this server was created from, so the catalog can show it as added.
    public var catalogID: String?

    public init(id: UUID = UUID(), name: String, kind: Kind = .stdio, isEnabled: Bool = true,
                command: String = "", arguments: [String] = [], environment: [String: String] = [:],
                secretKeys: [String] = [], workingDirectory: String = "", url: String = "",
                headers: [String: String] = [:], disabledTools: [String] = [],
                readOnlyTools: [String] = [], createdAt: Date = .now,
                oauthClientID: String? = nil, oauthScopes: String? = nil,
                oauthRedirectPort: Int? = nil, catalogID: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isEnabled = isEnabled
        self.command = command
        self.arguments = arguments
        self.environment = environment
        self.secretKeys = secretKeys
        self.workingDirectory = workingDirectory
        self.url = url
        self.headers = headers
        self.disabledTools = disabledTools
        self.readOnlyTools = readOnlyTools
        self.createdAt = createdAt
        self.oauthClientID = oauthClientID
        self.oauthScopes = oauthScopes
        self.oauthRedirectPort = oauthRedirectPort
        self.catalogID = catalogID
    }

    /// The prefix Nemo puts in front of each of this server's tool names so two servers can offer
    /// a tool with the same name. Derived from the display name so it stays stable and readable.
    public var toolPrefix: String {
        let slug = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }
        let trimmed = String(slug).split(separator: "_", omittingEmptySubsequences: true).joined(separator: "_")
        return trimmed.isEmpty ? "mcp_\(id.uuidString.prefix(8).lowercased())" : trimmed
    }

    /// Whether the configuration is complete enough to try connecting.
    public var isUsable: Bool {
        switch kind {
        case .stdio: !command.trimmingCharacters(in: .whitespaces).isEmpty
        case .http: URL(string: url)?.scheme?.hasPrefix("http") == true
        }
    }

    /// The Keychain account holding `key` for this server.
    public func secretAccount(for key: String) -> String { "mcp.\(id.uuidString).\(key)" }
}

/// Server configurations as one JSON file, with secret values in the Keychain.
///
/// A `nil` URL keeps everything in memory, which is what the tests use.
public final class MCPServerStore: @unchecked Sendable {
    private let url: URL?
    private let keychain: any MCPSecretStorage
    private let lock = NSLock()
    private var servers: [MCPServerConfig]
    /// OAuth tokens and registered client credentials, in the same secret storage.
    public let oauth: MCPOAuthStore

    public convenience init(url: URL?, keychain: Keychain? = Keychain()) {
        self.init(url: url, storage: keychain ?? InMemorySecretStorage())
    }

    public init(url: URL?, storage: any MCPSecretStorage) {
        self.url = url
        self.keychain = storage
        oauth = MCPOAuthStore(storage: storage)
        servers = Self.load(url) ?? []
    }

    public func all() -> [MCPServerConfig] { lock.withLock { servers } }

    public func server(id: UUID) -> MCPServerConfig? { lock.withLock { servers.first { $0.id == id } } }

    /// Adds the server, or replaces the one with the same id.
    public func save(_ server: MCPServerConfig) {
        let previousURL: String? = lock.withLock {
            let previous = servers.firstIndex(where: { $0.id == server.id }).map { servers[$0].url }
            if let index = servers.firstIndex(where: { $0.id == server.id }) {
                servers[index] = server
            } else {
                servers.append(server)
            }
            Self.write(servers, to: url)
            return previous
        }
        if let previousURL, previousURL != server.url { oauth.clear(for: server.id) }
    }

    @discardableResult
    public func update(id: UUID, _ change: (inout MCPServerConfig) -> Void) -> MCPServerConfig? {
        let result: (old: String, new: MCPServerConfig)? = lock.withLock {
            guard let index = servers.firstIndex(where: { $0.id == id }) else { return nil }
            let previousURL = servers[index].url
            change(&servers[index])
            Self.write(servers, to: url)
            return (previousURL, servers[index])
        }
        // A sign-in belongs to the address it was made for; a new address needs a new sign-in.
        if let result, result.old != result.new.url { oauth.clear(for: id) }
        return result?.new
    }

    /// Removes the server and every secret it owns, so deleting really deletes.
    public func delete(id: UUID) {
        let removed: MCPServerConfig? = lock.withLock {
            guard let index = servers.firstIndex(where: { $0.id == id }) else { return nil }
            let server = servers.remove(at: index)
            Self.write(servers, to: url)
            return server
        }
        guard let removed else { return }
        for key in removed.secretKeys { keychain.set(nil, for: removed.secretAccount(for: key)) }
        oauth.removeAll(for: removed.id)
    }

    // MARK: - Secrets

    public func setSecret(_ value: String?, for key: String, server: MCPServerConfig) {
        keychain.set(value, for: server.secretAccount(for: key))
        update(id: server.id) { stored in
            let hasValue = value?.isEmpty == false
            if hasValue, !stored.secretKeys.contains(key) {
                stored.secretKeys.append(key)
            } else if !hasValue {
                stored.secretKeys.removeAll { $0 == key }
            }
            // The value never belongs in the plain config, even as a leftover.
            switch stored.kind {
            case .stdio: stored.environment[key] = hasValue ? "" : nil
            case .http: stored.headers[key] = hasValue ? "" : nil
            }
        }
    }

    public func secret(for key: String, server: MCPServerConfig) -> String? {
        keychain.string(for: server.secretAccount(for: key))
    }

    /// The environment to launch a stdio server with, secrets filled in from the Keychain.
    public func resolvedEnvironment(for server: MCPServerConfig) -> [String: String] {
        var environment = server.environment
        for key in server.secretKeys {
            if let value = secret(for: key, server: server) { environment[key] = value }
        }
        return environment.filter { !$0.value.isEmpty }
    }

    /// The headers to send to an HTTP server, secrets filled in from the Keychain.
    public func resolvedHeaders(for server: MCPServerConfig) -> [String: String] {
        var headers = server.headers
        for key in server.secretKeys {
            if let value = secret(for: key, server: server) { headers[key] = value }
        }
        return headers.filter { !$0.value.isEmpty }
    }

    private static func load(_ url: URL?) -> [MCPServerConfig]? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode([MCPServerConfig].self, from: data)
    }

    private static func write(_ servers: [MCPServerConfig], to url: URL?) {
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(servers) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
