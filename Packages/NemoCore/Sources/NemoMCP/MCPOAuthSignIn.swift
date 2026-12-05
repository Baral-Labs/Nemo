import Foundation

/// Receives the browser's redirect on a loopback address. The app implements this with the Network
/// framework; tests use a fake.
public protocol OAuthRedirectReceiver: Sendable {
    /// Starts listening and returns the redirect URI to register and send (for example
    /// `http://127.0.0.1:51234/callback`). `port` is nil for any free port.
    func start(port: UInt16?) async throws -> URL
    /// The first redirect that carries a `code` or `error`. Throws `MCPAuthError.timedOut` after `timeout`
    /// and honours task cancellation.
    func waitForCallback(timeout: TimeInterval) async throws -> URL
    func stop() async
    /// The `state` the real redirect will carry. Redirects with any other state are refused and don't
    /// end the wait, so a stray or forged request can't cancel a sign-in.
    func expect(state: String) async
}

extension OAuthRedirectReceiver {
    public func expect(state: String) async {}
}

/// Signs in to one remote MCP server: discovery, client registration, the browser round trip with
/// PKCE, and the token exchange. The resulting tokens are saved in the OAuth store.
public struct MCPOAuthSignIn: Sendable {
    public typealias BrowserOpener = @Sendable (URL) async -> Bool

    private let http: any MCPHTTPClient
    private let store: MCPOAuthStore
    private let receiver: any OAuthRedirectReceiver
    private let openBrowser: BrowserOpener
    private let timeout: TimeInterval

    public init(http: any MCPHTTPClient, store: MCPOAuthStore, receiver: any OAuthRedirectReceiver,
                timeout: TimeInterval = 300, openBrowser: @escaping BrowserOpener) {
        self.http = http
        self.store = store
        self.receiver = receiver
        self.timeout = timeout
        self.openBrowser = openBrowser
    }

    public func signIn(to server: MCPServerConfig) async throws {
        guard server.kind == .http, let url = URL(string: server.url) else { throw MCPAuthError.notRequired }
        let discovery = MCPAuthDiscovery(http: http)
        let challenge = try await discovery.probe(url)
        let context = try await discovery.discover(
            serverURL: url, challenge: challenge,
            scopeOverride: server.oauthScopes.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 })

        let port = server.oauthRedirectPort.flatMap(UInt16.init(exactly:))
        let redirect = try await receiver.start(port: port)
        do {
            let credentials = try await authorize(server: server, context: context, redirect: redirect.absoluteString)
            store.save(credentials, for: server.id)
        } catch {
            await receiver.stop()
            throw error
        }
        await receiver.stop()
    }

    private func authorize(server: MCPServerConfig, context: MCPAuthContext, redirect: String) async throws -> MCPOAuthCredentials {
        let tokens = MCPOAuthTokenClient(http: http)
        let client: MCPOAuthClient
        if let id = server.oauthClientID?.trimmingCharacters(in: .whitespaces), !id.isEmpty {
            client = MCPOAuthClient(clientID: id, clientSecret: store.clientSecret(for: server.id),
                                    supported: context.server.tokenEndpointAuthMethods)
        } else {
            // The port changes between sign-ins, so a dynamic registration is only good for this one.
            client = try await tokens.register(with: context.server, redirectURI: redirect)
        }

        let pkce = PKCE.generate()
        let state = PKCE.randomToken(bytes: 32)
        guard let authorizeURL = MCPOAuthTokenClient.authorizationURL(
            context: context, clientID: client.clientID, redirectURI: redirect, state: state, pkce: pkce),
            MCPURLPolicy.isAllowed(authorizeURL) else { throw MCPAuthError.invalidResponse }
        await receiver.expect(state: state)
        guard await openBrowser(authorizeURL) else { throw MCPAuthError.browserUnavailable }

        let callback = try await receiver.waitForCallback(timeout: timeout)
        let code = try MCPOAuthCallback.code(from: callback, expectedState: state, issuer: context.server.issuer,
                                             issuerRequired: context.server.issuerInResponse)
        return try await tokens.exchange(code: code, pkce: pkce, redirectURI: redirect, client: client, context: context)
    }
}
