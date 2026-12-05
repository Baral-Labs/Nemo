import Foundation
import NemoAI

/// An authorization server's metadata (RFC 8414 / OpenID Connect Discovery), trimmed to what Nemo uses.
public struct MCPAuthServerMetadata: Sendable, Equatable {
    public var issuer: String
    public var authorizationEndpoint: URL
    public var tokenEndpoint: URL
    public var registrationEndpoint: URL?
    public var scopesSupported: [String]
    public var codeChallengeMethods: [String]
    public var tokenEndpointAuthMethods: [String]
    /// RFC 9207: whether the server adds `iss` to the authorization response.
    public var issuerInResponse: Bool

    /// Reads the document, or nil when a required field is missing or any endpoint fails the URL policy.
    init?(_ json: JSONValue) {
        guard let issuer = json["issuer"]?.string,
              let authorization = json["authorization_endpoint"]?.string.flatMap(URL.init(string:)),
              let token = json["token_endpoint"]?.string.flatMap(URL.init(string:)),
              MCPURLPolicy.isAllowed(authorization), MCPURLPolicy.isAllowed(token) else { return nil }
        let registration = json["registration_endpoint"]?.string.flatMap(URL.init(string:))
        if let registration, !MCPURLPolicy.isAllowed(registration) { return nil }
        self.issuer = issuer
        authorizationEndpoint = authorization
        tokenEndpoint = token
        registrationEndpoint = registration
        scopesSupported = json.strings("scopes_supported")
        codeChallengeMethods = json.strings("code_challenge_methods_supported")
        tokenEndpointAuthMethods = json.strings("token_endpoint_auth_methods_supported")
        issuerInResponse = json["authorization_response_iss_parameter_supported"]?.bool ?? false
    }

    /// Whether PKCE S256 is usable. A server that doesn't list its methods is given the benefit of the doubt.
    public var supportsS256: Bool { codeChallengeMethods.isEmpty || codeChallengeMethods.contains(PKCE.method) }
}

/// What discovery learned about how to sign in to one MCP server.
public struct MCPAuthContext: Sendable, Equatable {
    /// The canonical URL of the MCP server, sent as the `resource` parameter (RFC 8707).
    public var resource: String
    public var server: MCPAuthServerMetadata
    /// The scopes to request, space separated, or nil to leave it to the server.
    public var scope: String?
}

/// Finds the authorization server for an MCP server, following the MCP authorization specification:
/// the 401 challenge, then protected-resource metadata (RFC 9728), then authorization-server
/// metadata (RFC 8414 with the OpenID Connect fallback).
public struct MCPAuthDiscovery: Sendable {
    private let http: any MCPHTTPClient

    public init(http: any MCPHTTPClient) { self.http = http }

    /// Asks the server to initialize without credentials, to read the challenge it answers with.
    public func probe(_ serverURL: URL) async throws -> WWWAuthenticate? {
        guard MCPURLPolicy.isAllowed(serverURL) else { throw MCPAuthError.insecureURL(serverURL) }
        let initialize: JSONValue = [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": [
                "protocolVersion": .string(MCP.protocolVersion),
                "capabilities": .object([:]),
                "clientInfo": ["name": .string(MCP.clientName), "version": .string(MCP.clientVersion)],
            ],
        ]
        let response = try await http.send(MCPHTTPRequest(
            url: serverURL, method: "POST",
            headers: ["Content-Type": "application/json", "Accept": "application/json, text/event-stream",
                      "MCP-Protocol-Version": MCP.protocolVersion],
            body: Data(initialize.jsonString.utf8)))
        guard response.status == 401 || response.status == 403 else { throw MCPAuthError.notRequired }
        return response.headers["www-authenticate"].flatMap(WWWAuthenticate.parse) ?? WWWAuthenticate()
    }

    public func discover(serverURL: URL, challenge: WWWAuthenticate?, scopeOverride: String? = nil) async throws -> MCPAuthContext {
        guard MCPURLPolicy.isAllowed(serverURL), let resource = MCPURLPolicy.canonicalResource(serverURL) else {
            throw MCPAuthError.insecureURL(serverURL)
        }
        let resourceMetadata = try await protectedResource(serverURL: serverURL, resource: resource, challenge: challenge)
        // With no resource metadata the server may be its own authorization server (the pre-RFC 9728 behaviour).
        let issuers = resourceMetadata?.servers ?? [serverURL.origin]
        guard let issuer = issuers.first else {
            throw MCPAuthError.discoveryFailed("The server doesn't name an authorization server.")
        }
        let metadata = try await authorizationServer(issuer: issuer)
        guard metadata.supportsS256 else {
            throw MCPAuthError.discoveryFailed("The authorization server doesn't support PKCE.")
        }

        var scopes = Self.splitScopes(scopeOverride ?? challenge?.scope)
        if scopes.isEmpty { scopes = resourceMetadata?.scopesSupported ?? [] }
        if !scopes.isEmpty, metadata.scopesSupported.contains("offline_access"), !scopes.contains("offline_access") {
            scopes.append("offline_access")
        }
        return MCPAuthContext(resource: resource, server: metadata, scope: scopes.isEmpty ? nil : scopes.joined(separator: " "))
    }

    // MARK: - Protected resource metadata

    struct ResourceMetadata {
        var servers: [URL]
        var scopesSupported: [String]
    }

    func protectedResource(serverURL: URL, resource: String, challenge: WWWAuthenticate?) async throws -> ResourceMetadata? {
        var candidates: [URL] = []
        if let advertised = challenge?.resourceMetadata { candidates.append(advertised) }
        candidates += Self.wellKnown("oauth-protected-resource", for: serverURL)

        for candidate in candidates {
            guard MCPURLPolicy.isAllowed(candidate),
                  let json = try await fetchJSON(candidate), json["authorization_servers"] != nil else { continue }
            // The document must describe this server, or a hostile one could point us at its own login page.
            guard let described = json["resource"]?.string.flatMap(URL.init(string:)).flatMap(MCPURLPolicy.canonicalResource),
                  Self.describes(described, serverResource: resource) else {
                throw MCPAuthError.discoveryFailed("The server's sign-in metadata describes a different resource.")
            }
            let servers = json.strings("authorization_servers").compactMap(URL.init(string:)).filter(MCPURLPolicy.isAllowed)
            guard !servers.isEmpty else { throw MCPAuthError.discoveryFailed("The server lists no usable authorization server.") }
            return ResourceMetadata(servers: servers, scopesSupported: json.strings("scopes_supported"))
        }
        return nil
    }

    /// The metadata's resource must be the server's URL or a parent of it on the same origin.
    static func describes(_ described: String, serverResource: String) -> Bool {
        serverResource == described || serverResource.hasPrefix(described + "/")
    }

    // MARK: - Authorization server metadata

    func authorizationServer(issuer: URL) async throws -> MCPAuthServerMetadata {
        guard MCPURLPolicy.isAllowed(issuer) else { throw MCPAuthError.insecureURL(issuer) }
        let expected = Self.trimmed(issuer.absoluteString)
        for candidate in Self.metadataCandidates(issuer: issuer) {
            guard let json = try await fetchJSON(candidate), let metadata = MCPAuthServerMetadata(json) else { continue }
            // RFC 8414 §3.3: a document that names a different issuer can't be trusted for this one.
            guard Self.trimmed(metadata.issuer) == expected else {
                throw MCPAuthError.discoveryFailed("The authorization server's metadata names a different issuer.")
            }
            return metadata
        }
        throw MCPAuthError.discoveryFailed("The authorization server's metadata couldn't be found.")
    }

    private static func trimmed(_ issuer: String) -> String {
        issuer.hasSuffix("/") ? String(issuer.dropLast()) : issuer
    }

    static func metadataCandidates(issuer: URL) -> [URL] {
        guard var components = URLComponents(url: issuer, resolvingAgainstBaseURL: false) else { return [] }
        var path = components.path
        if path.hasSuffix("/") { path.removeLast() }
        func at(_ newPath: String) -> URL? {
            components.path = newPath
            components.query = nil
            components.fragment = nil
            return components.url
        }
        if path.isEmpty {
            return [at("/.well-known/oauth-authorization-server"), at("/.well-known/openid-configuration")].compactMap { $0 }
        }
        return [at("/.well-known/oauth-authorization-server" + path),
                at("/.well-known/openid-configuration" + path),
                at(path + "/.well-known/openid-configuration")].compactMap { $0 }
    }

    /// `/.well-known/<name>/<path>` first, then the origin's root, per RFC 9728.
    static func wellKnown(_ name: String, for url: URL) -> [URL] {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return [] }
        var path = components.path
        if path.hasSuffix("/") { path.removeLast() }
        components.query = nil
        components.fragment = nil
        var urls: [URL] = []
        if !path.isEmpty {
            components.path = "/.well-known/\(name)\(path)"
            if let url = components.url { urls.append(url) }
        }
        components.path = "/.well-known/\(name)"
        if let url = components.url { urls.append(url) }
        return urls
    }

    /// A metadata fetch: nil for "not there" (404 and the like), so the next candidate is tried.
    private func fetchJSON(_ url: URL) async throws -> JSONValue? {
        let response: MCPHTTPResponse
        do {
            response = try await http.send(MCPHTTPRequest(url: url, headers: ["Accept": "application/json"]))
        } catch let error as MCPAuthError {
            if case .insecureURL = error { throw error }
            return nil
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
        guard response.isSuccess else { return nil }
        return response.json
    }

    static func splitScopes(_ text: String?) -> [String] {
        (text ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
    }
}

extension URL {
    /// `scheme://host[:port]`, without a path.
    var origin: URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        return components.url ?? self
    }
}
