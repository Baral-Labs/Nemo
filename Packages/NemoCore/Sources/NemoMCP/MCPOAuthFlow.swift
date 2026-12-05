import Foundation
import NemoAI

/// A client identity at one authorization server: registered dynamically or entered by the user.
public struct MCPOAuthClient: Sendable, Equatable {
    public var clientID: String
    public var clientSecret: String?
    /// `none`, `client_secret_basic` or `client_secret_post`.
    public var authMethod: String

    public init(clientID: String, clientSecret: String? = nil, authMethod: String? = nil, supported: [String] = []) {
        self.clientID = clientID
        let secret = clientSecret?.isEmpty == false ? clientSecret : nil
        self.clientSecret = secret
        self.authMethod = authMethod ?? Self.method(hasSecret: secret != nil, supported: supported)
    }

    /// Picks how to authenticate at the token endpoint from what the server supports.
    static func method(hasSecret: Bool, supported: [String]) -> String {
        guard hasSecret else { return "none" }
        if supported.isEmpty || supported.contains("client_secret_basic") { return "client_secret_basic" }
        return supported.contains("client_secret_post") ? "client_secret_post" : "client_secret_basic"
    }
}

/// Tokens and what's needed to refresh them. Stored as one Keychain item, never anywhere else.
public struct MCPOAuthCredentials: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var scope: String?
    public var issuer: String
    public var tokenEndpoint: URL
    public var resource: String
    public var clientID: String
    public var clientSecret: String?
    public var authMethod: String

    /// Whether the access token is expired or about to be. A token without a known expiry is
    /// kept until the server rejects it.
    public func needsRefresh(now: Date, skew: TimeInterval = 60) -> Bool {
        guard let expiresAt else { return false }
        return now.addingTimeInterval(skew) >= expiresAt
    }

    var client: MCPOAuthClient { MCPOAuthClient(clientID: clientID, clientSecret: clientSecret, authMethod: authMethod) }
}

/// The OAuth requests, built and read without any I/O of their own.
public struct MCPOAuthTokenClient: Sendable {
    private let http: any MCPHTTPClient
    private let now: @Sendable () -> Date

    public init(http: any MCPHTTPClient, now: @escaping @Sendable () -> Date = { Date() }) {
        self.http = http
        self.now = now
    }

    // MARK: - Registration (RFC 7591)

    static func registrationRequest(endpoint: URL, redirectURI: String, supported: [String]) -> MCPHTTPRequest {
        // A native app can't keep a secret, so a public client is asked for unless the server insists otherwise.
        let method = supported.isEmpty || supported.contains("none") ? "none" : MCPOAuthClient.method(hasSecret: true, supported: supported)
        let body: JSONValue = [
            "client_name": .string(MCP.clientName),
            "redirect_uris": [.string(redirectURI)],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": .string(method),
            "application_type": "native",
        ]
        return MCPHTTPRequest(url: endpoint, method: "POST",
                              headers: ["Content-Type": "application/json", "Accept": "application/json"],
                              body: Data(body.jsonString.utf8))
    }

    public func register(with server: MCPAuthServerMetadata, redirectURI: String) async throws -> MCPOAuthClient {
        guard let endpoint = server.registrationEndpoint else { throw MCPAuthError.needsClientID }
        let response = try await http.send(Self.registrationRequest(
            endpoint: endpoint, redirectURI: redirectURI, supported: server.tokenEndpointAuthMethods))
        guard response.isSuccess, let json = response.json, let clientID = json["client_id"]?.string, !clientID.isEmpty else {
            throw MCPAuthError.registrationFailed(Self.errorText(response))
        }
        return MCPOAuthClient(clientID: clientID, clientSecret: json["client_secret"]?.string,
                              authMethod: json["token_endpoint_auth_method"]?.string, supported: server.tokenEndpointAuthMethods)
    }

    // MARK: - Authorization request

    public static func authorizationURL(context: MCPAuthContext, clientID: String, redirectURI: String,
                                        state: String, pkce: PKCE) -> URL? {
        guard var components = URLComponents(url: context.server.authorizationEndpoint, resolvingAgainstBaseURL: false) else { return nil }
        var items = components.queryItems ?? []
        items += [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: PKCE.method),
            URLQueryItem(name: "resource", value: context.resource),
        ]
        if let scope = context.scope { items.append(URLQueryItem(name: "scope", value: scope)) }
        components.queryItems = items
        // `+` in a query is a space to most servers, so make sure literal pluses are escaped.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    // MARK: - Token requests

    static func tokenRequest(endpoint: URL, client: MCPOAuthClient, resource: String, fields: [String: String]) -> MCPHTTPRequest {
        var form = fields
        form["resource"] = resource
        var headers = ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"]
        switch (client.authMethod, client.clientSecret) {
        case ("client_secret_basic", let secret?):
            let credentials = "\(formEscape(client.clientID)):\(formEscape(secret))"
            headers["Authorization"] = "Basic " + Data(credentials.utf8).base64EncodedString()
        case ("client_secret_post", let secret?):
            form["client_id"] = client.clientID
            form["client_secret"] = secret
        default:
            form["client_id"] = client.clientID
        }
        return MCPHTTPRequest(url: endpoint, method: "POST", headers: headers, body: form.formEncoded)
    }

    private static func formEscape(_ text: String) -> String {
        String(decoding: ["v": text].formEncoded.dropFirst(2), as: UTF8.self)
    }

    public func exchange(code: String, pkce: PKCE, redirectURI: String, client: MCPOAuthClient,
                         context: MCPAuthContext) async throws -> MCPOAuthCredentials {
        let request = Self.tokenRequest(endpoint: context.server.tokenEndpoint, client: client, resource: context.resource, fields: [
            "grant_type": "authorization_code", "code": code, "redirect_uri": redirectURI, "code_verifier": pkce.verifier,
        ])
        let response = try await http.send(request)
        guard let credentials = Self.credentials(
            from: response, previous: nil, now: now(), issuer: context.server.issuer,
            endpoint: context.server.tokenEndpoint, resource: context.resource, client: client) else {
            throw MCPAuthError.tokenRequestFailed(Self.errorText(response))
        }
        return credentials
    }

    /// Trades the refresh token for a new access token. The server may rotate the refresh token, in
    /// which case the old one is dead, so the new one must be the one that's kept.
    public func refresh(_ credentials: MCPOAuthCredentials) async throws -> MCPOAuthCredentials {
        guard let refreshToken = credentials.refreshToken else { throw MCPAuthError.sessionExpired }
        let request = Self.tokenRequest(endpoint: credentials.tokenEndpoint, client: credentials.client,
                                        resource: credentials.resource,
                                        fields: ["grant_type": "refresh_token", "refresh_token": refreshToken])
        let response = try await http.send(request)
        if let renewed = Self.credentials(from: response, previous: credentials, now: now(), issuer: credentials.issuer,
                                          endpoint: credentials.tokenEndpoint, resource: credentials.resource,
                                          client: credentials.client) {
            return renewed
        }
        // A refused refresh token is final; anything else (a 5xx, a dropped connection) may pass.
        let error = response.json?["error"]?.string
        if error == "invalid_grant" || error == "invalid_client" || error == "unauthorized_client"
            || (400..<500).contains(response.status) && response.status != 429 && response.status != 408 {
            throw MCPAuthError.sessionExpired
        }
        throw MCPAuthError.tokenRequestFailed(Self.errorText(response))
    }

    static func credentials(from response: MCPHTTPResponse, previous: MCPOAuthCredentials?, now: Date,
                            issuer: String, endpoint: URL, resource: String, client: MCPOAuthClient) -> MCPOAuthCredentials? {
        guard response.isSuccess, let json = response.json, let token = json["access_token"]?.string, !token.isEmpty else { return nil }
        if let type = json["token_type"]?.string, type.lowercased() != "bearer" { return nil }
        var expiry: Date?
        if let seconds = json["expires_in"]?.number, seconds.isFinite, seconds > 0 {
            expiry = now.addingTimeInterval(min(seconds, 365 * 86_400))
        }
        return MCPOAuthCredentials(
            accessToken: token,
            refreshToken: json["refresh_token"]?.string ?? previous?.refreshToken,
            expiresAt: expiry, scope: json["scope"]?.string ?? previous?.scope,
            issuer: issuer, tokenEndpoint: endpoint, resource: resource,
            clientID: client.clientID, clientSecret: client.clientSecret, authMethod: client.authMethod)
    }

    /// A short, user-safe description of a failed request. Never includes tokens or request bodies.
    static func errorText(_ response: MCPHTTPResponse) -> String {
        let json = response.json
        let code = json?["error"]?.string
        let detail = json?["error_description"]?.string
        let text = [code, detail].compactMap { $0 }.joined(separator: ": ")
        return text.isEmpty ? "The server answered with status \(response.status)." : String(text.prefix(300))
    }
}

/// Reads the redirect the browser sends back to Nemo.
public enum MCPOAuthCallback {
    /// Returns the authorization code, or throws when the response is an error, carries the wrong
    /// `state`, or comes from a different authorization server than the one Nemo started with.
    public static func code(from url: URL, expectedState: String, issuer: String, issuerRequired: Bool) throws -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

        // State first: nothing else in a response with the wrong state can be trusted.
        guard let state = value("state"), state == expectedState else {
            throw MCPAuthError.callbackInvalid("The state didn't match, so the response was ignored.")
        }
        if let received = value("iss") {
            guard received == issuer else {
                throw MCPAuthError.callbackInvalid("The response came from a different authorization server.")
            }
        } else if issuerRequired {
            throw MCPAuthError.callbackInvalid("The response didn't say which server it came from.")
        }
        if let error = value("error") {
            throw MCPAuthError.denied(error == "access_denied" ? "Access was denied." : String(error.prefix(100)))
        }
        guard let code = value("code"), !code.isEmpty else {
            throw MCPAuthError.callbackInvalid("The response had no authorization code.")
        }
        return code
    }
}
