import Foundation

/// Supplies bearer tokens to a transport and renews them.
public protocol MCPRequestAuthorizer: Sendable {
    /// The token to send now, renewed first if it is about to expire. Nil when there is no sign-in.
    func authorization() async throws -> String?
    /// Called after the server answered 401 to `rejected`. Returns a different token to retry with, or
    /// throws when the sign-in can't be renewed.
    func renewAfterRejection(of rejected: String?) async throws -> String
}

/// Keeps one server's access token fresh. Refreshing is serialized, so concurrent requests (and
/// rotating refresh tokens) never race each other into a revoked token.
public actor MCPOAuthAuthorizer: MCPRequestAuthorizer {
    private let serverID: UUID
    /// The canonical URL of the server tokens are sent to. A token issued for another URL is never used.
    private let resource: String?
    private let store: MCPOAuthStore
    private let tokens: MCPOAuthTokenClient
    private let now: @Sendable () -> Date
    private var inFlight: Task<MCPOAuthCredentials, any Error>?

    public init(serverID: UUID, resource: String? = nil, store: MCPOAuthStore, http: any MCPHTTPClient,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.serverID = serverID
        self.resource = resource
        self.store = store
        self.now = now
        tokens = MCPOAuthTokenClient(http: http, now: now)
    }

    /// The saved sign-in, but only when it was issued for this server's current address.
    private func currentCredentials() -> MCPOAuthCredentials? {
        guard let credentials = store.credentials(for: serverID) else { return nil }
        if let resource, credentials.resource != resource { return nil }
        return credentials
    }

    public func authorization() async throws -> String? {
        guard let credentials = currentCredentials() else { return nil }
        guard credentials.needsRefresh(now: now()) else { return credentials.accessToken }
        // An expired token with no way to refresh is still worth one try: the server decides.
        guard credentials.refreshToken != nil else { return credentials.accessToken }
        return try await refreshed(from: credentials).accessToken
    }

    public func renewAfterRejection(of rejected: String?) async throws -> String {
        guard let credentials = currentCredentials() else { throw MCPAuthError.sessionExpired }
        // Another request already renewed it while this one was in flight.
        if credentials.accessToken != rejected { return credentials.accessToken }
        guard credentials.refreshToken != nil else {
            store.clear(for: serverID)
            throw MCPAuthError.sessionExpired
        }
        return try await refreshed(from: credentials).accessToken
    }

    private func refreshed(from credentials: MCPOAuthCredentials) async throws -> MCPOAuthCredentials {
        if let inFlight { return try await inFlight.value }
        let tokens = tokens, store = store, id = serverID
        let task = Task<MCPOAuthCredentials, any Error> {
            do {
                let renewed = try await tokens.refresh(credentials)
                store.save(renewed, for: id)
                return renewed
            } catch MCPAuthError.sessionExpired {
                store.clear(for: id)
                throw MCPAuthError.sessionExpired
            }
        }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }
}
