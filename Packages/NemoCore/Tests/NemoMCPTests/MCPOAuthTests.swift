import Foundation
import NemoAI
import Testing
@testable import NemoMCP

/// Answers OAuth requests from a route table and remembers what was asked.
final class StubHTTP: MCPHTTPClient, @unchecked Sendable {
    typealias Handler = @Sendable (MCPHTTPRequest) -> MCPHTTPResponse?

    private let lock = NSLock()
    private var routes: [String: [MCPHTTPResponse]] = [:]
    private var seen: [MCPHTTPRequest] = []

    /// Queues answers for `method url`; the last one repeats.
    func route(_ key: String, _ responses: MCPHTTPResponse...) { lock.withLock { routes[key] = responses } }

    var requests: [MCPHTTPRequest] { lock.withLock { seen } }

    func send(_ request: MCPHTTPRequest) async throws -> MCPHTTPResponse {
        lock.withLock {
            seen.append(request)
            let key = "\(request.method) \(request.url.absoluteString)"
            guard var queue = routes[key], let first = queue.first else { return MCPHTTPResponse(status: 404) }
            if queue.count > 1 { queue.removeFirst() }
            routes[key] = queue
            return first
        }
    }

    static func json(_ value: JSONValue, status: Int = 200, headers: [String: String] = [:]) -> MCPHTTPResponse {
        MCPHTTPResponse(status: status, headers: headers, body: Data(value.jsonString.utf8))
    }
}

private func form(_ request: MCPHTTPRequest) -> [String: String] {
    let text = String(decoding: request.body ?? Data(), as: UTF8.self)
    var result: [String: String] = [:]
    for pair in text.split(separator: "&") {
        let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
        result[parts[0]] = (parts.count > 1 ? parts[1] : "").removingPercentEncoding
    }
    return result
}

private let asMetadata: JSONValue = [
    "issuer": "https://auth.example.com",
    "authorization_endpoint": "https://auth.example.com/authorize",
    "token_endpoint": "https://auth.example.com/token",
    "registration_endpoint": "https://auth.example.com/register",
    "scopes_supported": ["read", "write", "offline_access"],
    "code_challenge_methods_supported": ["S256"],
    "token_endpoint_auth_methods_supported": ["none", "client_secret_basic"],
]

@Suite struct WWWAuthenticateTests {
    @Test func readsTheResourceMetadataAndScope() {
        let header = #"Bearer realm="mcp", resource_metadata="https://example.com/.well-known/oauth-protected-resource", scope="read write""#
        let challenge = WWWAuthenticate.parse(header)
        #expect(challenge?.resourceMetadata?.absoluteString == "https://example.com/.well-known/oauth-protected-resource")
        #expect(challenge?.scope == "read write")
        #expect(challenge?.realm == "mcp")
    }

    @Test func ignoresOtherSchemesAndHandlesUnquotedValues() {
        let challenge = WWWAuthenticate.parse(#"Basic realm="x", Bearer error=invalid_token, scope="a""#)
        #expect(challenge?.error == "invalid_token")
        #expect(challenge?.scope == "a")
        #expect(challenge?.realm == nil)
        #expect(WWWAuthenticate.parse(#"Basic realm="x""#) == nil)
        #expect(WWWAuthenticate.parse("") == nil)
    }

    @Test func aBareBearerIsAChallengeWithNoParameters() {
        #expect(WWWAuthenticate.parse("Bearer")?.parameters.isEmpty == true)
    }
}

@Suite struct PKCETests {
    @Test func matchesTheRFC7636Vector() {
        #expect(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func generatesUniqueURLSafeVerifiers() {
        let a = PKCE.generate(), b = PKCE.generate()
        #expect(a.verifier != b.verifier)
        #expect(a.verifier.count == 43)
        #expect(!a.verifier.contains { "+/=".contains($0) })
        #expect(a.challenge == PKCE.challenge(for: a.verifier))
    }
}

@Suite struct URLPolicyTests {
    @Test func allowsHTTPSAndLoopbackHTTPOnly() {
        #expect(MCPURLPolicy.isAllowed(URL(string: "https://example.com/x")!))
        #expect(MCPURLPolicy.isAllowed(URL(string: "http://localhost:8080/x")!))
        #expect(MCPURLPolicy.isAllowed(URL(string: "http://127.0.0.1/x")!))
        #expect(!MCPURLPolicy.isAllowed(URL(string: "http://example.com/x")!))
        #expect(!MCPURLPolicy.isAllowed(URL(string: "ftp://example.com/x")!))
        #expect(!MCPURLPolicy.isAllowed(URL(string: "https://169.254.169.254/latest")!))
        #expect(!MCPURLPolicy.isAllowed(URL(string: "https://user:pw@example.com/x")!))
    }

    @Test func comparesOriginsWithDefaultPorts() {
        #expect(MCPURLPolicy.sameOrigin(URL(string: "https://a.com/x")!, URL(string: "https://A.com:443/y")!))
        #expect(!MCPURLPolicy.sameOrigin(URL(string: "https://a.com/x")!, URL(string: "https://a.com:444/x")!))
        #expect(!MCPURLPolicy.sameOrigin(URL(string: "https://a.com/x")!, URL(string: "http://a.com/x")!))
    }

    @Test func canonicalResourceDropsTheTrailingSlashAndFragment() {
        #expect(MCPURLPolicy.canonicalResource(URL(string: "https://Example.com/mcp/#frag")!) == "https://example.com/mcp")
    }
}

@Suite struct OAuthDiscoveryTests {
    private let server = URL(string: "https://mcp.example.com/mcp")!

    private func prm(resource: String = "https://mcp.example.com/mcp", servers: [String] = ["https://auth.example.com"]) -> MCPHTTPResponse {
        StubHTTP.json(["resource": .string(resource), "authorization_servers": .array(servers.map { .string($0) }),
                       "scopes_supported": ["read"]])
    }

    @Test func probeReadsTheChallenge() async throws {
        let http = StubHTTP()
        http.route("POST https://mcp.example.com/mcp", MCPHTTPResponse(
            status: 401, headers: ["WWW-Authenticate": #"Bearer resource_metadata="https://mcp.example.com/prm""#]))
        let challenge = try await MCPAuthDiscovery(http: http).probe(server)
        #expect(challenge?.resourceMetadata?.absoluteString == "https://mcp.example.com/prm")
    }

    @Test func probeReportsAServerThatNeedsNoSignIn() async {
        let http = StubHTTP()
        http.route("POST https://mcp.example.com/mcp", MCPHTTPResponse(status: 200))
        await #expect(throws: MCPAuthError.notRequired) { try await MCPAuthDiscovery(http: http).probe(server) }
    }

    @Test func followsTheAdvertisedMetadataThenTheAuthorizationServer() async throws {
        let http = StubHTTP()
        http.route("GET https://mcp.example.com/prm", prm())
        http.route("GET https://auth.example.com/.well-known/oauth-authorization-server", StubHTTP.json(asMetadata))
        let challenge = WWWAuthenticate(parameters: ["resource_metadata": "https://mcp.example.com/prm"])
        let context = try await MCPAuthDiscovery(http: http).discover(serverURL: server, challenge: challenge)
        #expect(context.resource == "https://mcp.example.com/mcp")
        #expect(context.server.tokenEndpoint.absoluteString == "https://auth.example.com/token")
        #expect(context.scope == "read offline_access")
    }

    @Test func fallsBackToTheWellKnownPathsAndOpenIDConfiguration() async throws {
        let http = StubHTTP()
        http.route("GET https://mcp.example.com/.well-known/oauth-protected-resource", prm())
        http.route("GET https://auth.example.com/.well-known/openid-configuration", StubHTTP.json(asMetadata))
        let context = try await MCPAuthDiscovery(http: http).discover(serverURL: server, challenge: WWWAuthenticate())
        #expect(context.server.issuer == "https://auth.example.com")
        let asked = http.requests.map(\.url.absoluteString)
        #expect(asked.first == "https://mcp.example.com/.well-known/oauth-protected-resource/mcp")
        #expect(asked.contains("https://auth.example.com/.well-known/oauth-authorization-server"))
    }

    @Test func usesTheServerItselfWhenThereIsNoResourceMetadata() async throws {
        let http = StubHTTP()
        var own = asMetadata.object ?? [:]
        own["issuer"] = "https://mcp.example.com"
        http.route("GET https://mcp.example.com/.well-known/oauth-authorization-server", StubHTTP.json(.object(own)))
        let context = try await MCPAuthDiscovery(http: http).discover(serverURL: server, challenge: nil)
        #expect(context.server.issuer == "https://mcp.example.com")
    }

    @Test func buildsPathAwareMetadataCandidates() {
        let urls = MCPAuthDiscovery.metadataCandidates(issuer: URL(string: "https://auth.example.com/tenant1")!).map(\.absoluteString)
        #expect(urls == ["https://auth.example.com/.well-known/oauth-authorization-server/tenant1",
                         "https://auth.example.com/.well-known/openid-configuration/tenant1",
                         "https://auth.example.com/tenant1/.well-known/openid-configuration"])
    }

    @Test func rejectsMetadataForADifferentResource() async {
        let http = StubHTTP()
        http.route("GET https://mcp.example.com/prm", prm(resource: "https://evil.example.net/mcp"))
        let challenge = WWWAuthenticate(parameters: ["resource_metadata": "https://mcp.example.com/prm"])
        await #expect(throws: MCPAuthError.self) {
            try await MCPAuthDiscovery(http: http).discover(serverURL: server, challenge: challenge)
        }
    }

    @Test func rejectsAMetadataDocumentWithAnotherIssuer() async {
        let http = StubHTTP()
        http.route("GET https://mcp.example.com/prm", prm())
        var other = asMetadata.object ?? [:]
        other["issuer"] = "https://elsewhere.example.org"
        http.route("GET https://auth.example.com/.well-known/oauth-authorization-server", StubHTTP.json(.object(other)))
        let challenge = WWWAuthenticate(parameters: ["resource_metadata": "https://mcp.example.com/prm"])
        await #expect(throws: MCPAuthError.self) {
            try await MCPAuthDiscovery(http: http).discover(serverURL: server, challenge: challenge)
        }
    }

    @Test func neverFetchesInsecureMetadataURLs() async throws {
        let http = StubHTTP()
        http.route("GET https://mcp.example.com/.well-known/oauth-protected-resource", prm(servers: ["http://auth.example.com"]))
        await #expect(throws: MCPAuthError.self) {
            try await MCPAuthDiscovery(http: http).discover(serverURL: server, challenge: nil)
        }
        #expect(!http.requests.contains { $0.url.scheme == "http" })
        await #expect(throws: MCPAuthError.self) {
            try await MCPAuthDiscovery(http: http).discover(serverURL: URL(string: "http://mcp.example.com/mcp")!, challenge: nil)
        }
    }

    @Test func refusesEndpointsThatAreNotHTTPS() {
        var insecure = asMetadata.object ?? [:]
        insecure["token_endpoint"] = "http://auth.example.com/token"
        #expect(MCPAuthServerMetadata(.object(insecure)) == nil)
        #expect(MCPAuthServerMetadata(asMetadata) != nil)
    }

    @Test func aScopeOverrideBeatsTheChallenge() async throws {
        let http = StubHTTP()
        http.route("GET https://mcp.example.com/prm", prm())
        http.route("GET https://auth.example.com/.well-known/oauth-authorization-server", StubHTTP.json(asMetadata))
        let challenge = WWWAuthenticate(parameters: ["resource_metadata": "https://mcp.example.com/prm", "scope": "other"])
        let context = try await MCPAuthDiscovery(http: http).discover(serverURL: server, challenge: challenge, scopeOverride: "chat:write")
        #expect(context.scope == "chat:write offline_access")
    }
}

@Suite struct OAuthTokenTests {
    private func context(registration: Bool = true) -> MCPAuthContext {
        var json = asMetadata.object ?? [:]
        if !registration { json["registration_endpoint"] = nil }
        return MCPAuthContext(resource: "https://mcp.example.com/mcp", server: MCPAuthServerMetadata(.object(json))!, scope: "read")
    }

    @Test func buildsTheAuthorizationURL() throws {
        let pkce = PKCE(verifier: "v")
        let url = try #require(MCPOAuthTokenClient.authorizationURL(
            context: context(), clientID: "abc", redirectURI: "http://127.0.0.1:5555/callback", state: "st", pkce: pkce))
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["response_type"] == "code")
        #expect(items["client_id"] == "abc")
        #expect(items["redirect_uri"] == "http://127.0.0.1:5555/callback")
        #expect(items["state"] == "st")
        #expect(items["code_challenge"] == pkce.challenge)
        #expect(items["code_challenge_method"] == "S256")
        #expect(items["resource"] == "https://mcp.example.com/mcp")
        #expect(items["scope"] == "read")
        #expect(url.host == "auth.example.com")
    }

    @Test func registersADynamicClient() async throws {
        let http = StubHTTP()
        http.route("POST https://auth.example.com/register", StubHTTP.json(["client_id": "dyn-1"], status: 201))
        let client = try await MCPOAuthTokenClient(http: http).register(with: context().server, redirectURI: "http://127.0.0.1:1/callback")
        #expect(client.clientID == "dyn-1")
        #expect(client.authMethod == "none")
        let body = JSONValue.parse(String(decoding: http.requests[0].body ?? Data(), as: UTF8.self))
        #expect(body?["redirect_uris"]?.array?.first?.string == "http://127.0.0.1:1/callback")
        #expect(body?["application_type"]?.string == "native")
    }

    @Test func needsAClientIDWhenThereIsNoRegistrationEndpoint() async {
        await #expect(throws: MCPAuthError.needsClientID) {
            try await MCPOAuthTokenClient(http: StubHTTP()).register(with: context(registration: false).server, redirectURI: "x")
        }
    }

    @Test func reportsARefusedRegistration() async {
        let http = StubHTTP()
        http.route("POST https://auth.example.com/register", StubHTTP.json(["error": "invalid_redirect_uri"], status: 400))
        await #expect(throws: MCPAuthError.self) {
            try await MCPOAuthTokenClient(http: http).register(with: context().server, redirectURI: "x")
        }
    }

    @Test func exchangesTheCodeWithPKCEAndResource() async throws {
        let http = StubHTTP()
        http.route("POST https://auth.example.com/token", StubHTTP.json(
            ["access_token": "AT", "token_type": "Bearer", "expires_in": 3600, "refresh_token": "RT"]))
        let now = Date(timeIntervalSince1970: 1_000_000)
        let credentials = try await MCPOAuthTokenClient(http: http, now: { now }).exchange(
            code: "the-code", pkce: PKCE(verifier: "ver"), redirectURI: "http://127.0.0.1:9/callback",
            client: MCPOAuthClient(clientID: "cid"), context: context())
        let sent = form(http.requests[0])
        #expect(sent["grant_type"] == "authorization_code")
        #expect(sent["code"] == "the-code")
        #expect(sent["code_verifier"] == "ver")
        #expect(sent["resource"] == "https://mcp.example.com/mcp")
        #expect(sent["client_id"] == "cid")
        #expect(credentials.accessToken == "AT")
        #expect(credentials.refreshToken == "RT")
        #expect(credentials.expiresAt == now.addingTimeInterval(3600))
    }

    @Test func authenticatesAConfidentialClientWithBasic() async throws {
        let http = StubHTTP()
        http.route("POST https://auth.example.com/token", StubHTTP.json(["access_token": "AT", "token_type": "bearer"]))
        let client = MCPOAuthClient(clientID: "cid", clientSecret: "sec", supported: ["client_secret_basic"])
        _ = try await MCPOAuthTokenClient(http: http).exchange(
            code: "c", pkce: PKCE(verifier: "v"), redirectURI: "r", client: client, context: context())
        let request = http.requests[0]
        #expect(request.headers["Authorization"] == "Basic " + Data("cid:sec".utf8).base64EncodedString())
        #expect(form(request)["client_secret"] == nil)
    }

    @Test func postsTheSecretWhenOnlyThatIsSupported() {
        let client = MCPOAuthClient(clientID: "cid", clientSecret: "sec", supported: ["client_secret_post"])
        let request = MCPOAuthTokenClient.tokenRequest(
            endpoint: URL(string: "https://a.com/t")!, client: client, resource: "r", fields: ["grant_type": "x"])
        #expect(form(request)["client_secret"] == "sec")
        #expect(request.headers["Authorization"] == nil)
    }

    @Test func aSuccessWithNoAccessTokenIsAnError() async {
        let http = StubHTTP()
        http.route("POST https://auth.example.com/token", StubHTTP.json(["ok": false, "error": "invalid_code"]))
        await #expect(throws: MCPAuthError.self) {
            try await MCPOAuthTokenClient(http: http).exchange(
                code: "c", pkce: PKCE(verifier: "v"), redirectURI: "r", client: MCPOAuthClient(clientID: "c"), context: context())
        }
    }

    private func stored(expiresIn: TimeInterval?, now: Date, refresh: String? = "RT-old") -> MCPOAuthCredentials {
        MCPOAuthCredentials(accessToken: "AT-old", refreshToken: refresh, expiresAt: expiresIn.map { now.addingTimeInterval($0) },
                            scope: nil, issuer: "https://auth.example.com",
                            tokenEndpoint: URL(string: "https://auth.example.com/token")!,
                            resource: "https://mcp.example.com/mcp", clientID: "cid", clientSecret: nil, authMethod: "none")
    }

    @Test func decidesWhenToRefresh() {
        let now = Date(timeIntervalSince1970: 5000)
        #expect(!stored(expiresIn: 3600, now: now).needsRefresh(now: now))
        #expect(stored(expiresIn: 30, now: now).needsRefresh(now: now))
        #expect(stored(expiresIn: -10, now: now).needsRefresh(now: now))
        #expect(!stored(expiresIn: nil, now: now).needsRefresh(now: now))
    }

    @Test func rotatesTheRefreshToken() async throws {
        let http = StubHTTP()
        http.route("POST https://auth.example.com/token", StubHTTP.json(["access_token": "AT-new", "refresh_token": "RT-new", "expires_in": 60]))
        let now = Date(timeIntervalSince1970: 5000)
        let renewed = try await MCPOAuthTokenClient(http: http, now: { now }).refresh(stored(expiresIn: -1, now: now))
        #expect(renewed.accessToken == "AT-new")
        #expect(renewed.refreshToken == "RT-new")
        #expect(form(http.requests[0])["refresh_token"] == "RT-old")
        #expect(form(http.requests[0])["grant_type"] == "refresh_token")
    }

    @Test func keepsTheOldRefreshTokenWhenNoneIsRotated() async throws {
        let http = StubHTTP()
        http.route("POST https://auth.example.com/token", StubHTTP.json(["access_token": "AT-new"]))
        let renewed = try await MCPOAuthTokenClient(http: http).refresh(stored(expiresIn: -1, now: Date()))
        #expect(renewed.refreshToken == "RT-old")
    }

    @Test func aRevokedRefreshTokenMeansSignInAgain() async {
        let http = StubHTTP()
        http.route("POST https://auth.example.com/token", StubHTTP.json(["error": "invalid_grant"], status: 400))
        await #expect(throws: MCPAuthError.sessionExpired) {
            try await MCPOAuthTokenClient(http: http).refresh(stored(expiresIn: -1, now: Date()))
        }
    }

    @Test func aServerErrorDuringRefreshIsNotFinal() async {
        let http = StubHTTP()
        http.route("POST https://auth.example.com/token", MCPHTTPResponse(status: 503))
        do {
            _ = try await MCPOAuthTokenClient(http: http).refresh(stored(expiresIn: -1, now: Date()))
            Issue.record("Expected a failure")
        } catch {
            #expect(error as? MCPAuthError != .sessionExpired)
        }
    }
}

@Suite struct OAuthCallbackTests {
    private func url(_ query: String) -> URL { URL(string: "http://127.0.0.1:1/callback?\(query)")! }

    @Test func returnsTheCodeWhenTheStateMatches() throws {
        let code = try MCPOAuthCallback.code(from: url("code=abc&state=s1"), expectedState: "s1", issuer: "https://a", issuerRequired: false)
        #expect(code == "abc")
    }

    @Test func rejectsAWrongOrMissingState() {
        #expect(throws: MCPAuthError.self) { try MCPOAuthCallback.code(from: url("code=abc&state=zzz"), expectedState: "s1", issuer: "i", issuerRequired: false) }
        #expect(throws: MCPAuthError.self) { try MCPOAuthCallback.code(from: url("code=abc"), expectedState: "s1", issuer: "i", issuerRequired: false) }
    }

    @Test func checksTheIssuerWhenPresentOrRequired() throws {
        #expect(throws: MCPAuthError.self) { try MCPOAuthCallback.code(from: url("code=a&state=s&iss=https://evil"), expectedState: "s", issuer: "https://a", issuerRequired: false) }
        #expect(throws: MCPAuthError.self) { try MCPOAuthCallback.code(from: url("code=a&state=s"), expectedState: "s", issuer: "https://a", issuerRequired: true) }
        #expect(try MCPOAuthCallback.code(from: url("code=a&state=s&iss=https://a"), expectedState: "s", issuer: "https://a", issuerRequired: true) == "a")
    }

    @Test func surfacesADenial() {
        #expect(throws: MCPAuthError.self) { try MCPOAuthCallback.code(from: url("error=access_denied&state=s"), expectedState: "s", issuer: "i", issuerRequired: false) }
    }

    @Test func rejectsAResponseWithoutACode() {
        #expect(throws: MCPAuthError.self) { try MCPOAuthCallback.code(from: url("state=s"), expectedState: "s", issuer: "i", issuerRequired: false) }
    }
}

/// A receiver that "redirects" straight away, optionally with a tampered state.
private final class FakeReceiver: OAuthRedirectReceiver, @unchecked Sendable {
    var port: UInt16?
    var stopped = false
    var tamper = false
    var timeOut = false
    private let lock = NSLock()
    private var redirect: URL?

    func start(port: UInt16?) async throws -> URL {
        self.port = port
        let url = URL(string: "http://127.0.0.1:\(port ?? 4321)/callback")!
        lock.withLock { redirect = url }
        return url
    }

    /// Set by the browser opener once it has seen the authorization URL.
    var authorizationURL: URL?

    func waitForCallback(timeout: TimeInterval) async throws -> URL {
        if timeOut { throw MCPAuthError.timedOut }
        let items = URLComponents(url: authorizationURL!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let state = items.first { $0.name == "state" }?.value ?? ""
        return URL(string: "http://127.0.0.1:4321/callback?code=CODE&state=\(tamper ? "bad" : state)")!
    }

    func stop() async { stopped = true }

    var expectedState: String?
    func expect(state: String) async { expectedState = state }
}

@Suite struct OAuthSignInTests {
    private func setUp() -> (StubHTTP, MCPOAuthStore, MCPServerConfig) {
        let http = StubHTTP()
        http.route("POST https://mcp.example.com/mcp", MCPHTTPResponse(
            status: 401, headers: ["WWW-Authenticate": #"Bearer resource_metadata="https://mcp.example.com/prm""#]))
        http.route("GET https://mcp.example.com/prm", StubHTTP.json([
            "resource": "https://mcp.example.com/mcp", "authorization_servers": ["https://auth.example.com"]]))
        http.route("GET https://auth.example.com/.well-known/oauth-authorization-server", StubHTTP.json(asMetadata))
        http.route("POST https://auth.example.com/register", StubHTTP.json(["client_id": "dyn"], status: 201))
        http.route("POST https://auth.example.com/token", StubHTTP.json(
            ["access_token": "AT", "refresh_token": "RT", "expires_in": 3600, "token_type": "Bearer"]))
        let server = MCPServerConfig(name: "Example", kind: .http, url: "https://mcp.example.com/mcp")
        return (http, MCPOAuthStore(storage: InMemorySecretStorage()), server)
    }

    @Test func signsInEndToEndAndStoresTheTokensInTheStore() async throws {
        let (http, store, server) = setUp()
        let receiver = FakeReceiver()
        let signIn = MCPOAuthSignIn(http: http, store: store, receiver: receiver) { url in
            receiver.authorizationURL = url
            return true
        }
        try await signIn.signIn(to: server)
        let credentials = try #require(store.credentials(for: server.id))
        #expect(credentials.accessToken == "AT")
        #expect(credentials.refreshToken == "RT")
        #expect(credentials.clientID == "dyn")
        #expect(receiver.stopped)
        let sentState = receiver.authorizationURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
            .queryItems?.first { $0.name == "state" }?.value
        #expect(receiver.expectedState != nil && receiver.expectedState == sentState)
        #expect(form(http.requests.last!)["code"] == "CODE")
    }

    @Test func aTamperedStateStoresNothing() async {
        let (http, store, server) = setUp()
        let receiver = FakeReceiver()
        receiver.tamper = true
        let signIn = MCPOAuthSignIn(http: http, store: store, receiver: receiver) { url in
            receiver.authorizationURL = url
            return true
        }
        await #expect(throws: MCPAuthError.self) { try await signIn.signIn(to: server) }
        #expect(!store.isSignedIn(server.id))
        #expect(receiver.stopped)
        #expect(!http.requests.contains { $0.url.path == "/token" })
    }

    @Test func aTimeoutStopsTheReceiver() async {
        let (http, store, server) = setUp()
        let receiver = FakeReceiver()
        receiver.timeOut = true
        let signIn = MCPOAuthSignIn(http: http, store: store, receiver: receiver) { _ in true }
        await #expect(throws: MCPAuthError.timedOut) { try await signIn.signIn(to: server) }
        #expect(receiver.stopped)
    }

    @Test func aBrowserThatWontOpenIsReported() async {
        let (http, store, server) = setUp()
        let receiver = FakeReceiver()
        let signIn = MCPOAuthSignIn(http: http, store: store, receiver: receiver) { _ in false }
        await #expect(throws: MCPAuthError.browserUnavailable) { try await signIn.signIn(to: server) }
    }

    @Test func usesAPreRegisteredClientAndTheFixedPort() async throws {
        var (http, store, server) = setUp()
        server.oauthClientID = "my-app"
        server.oauthRedirectPort = 53682
        store.setClientSecret("shh", for: server.id)
        let receiver = FakeReceiver()
        let signIn = MCPOAuthSignIn(http: http, store: store, receiver: receiver) { url in
            receiver.authorizationURL = url
            return true
        }
        try await signIn.signIn(to: server)
        #expect(receiver.port == 53682)
        #expect(!http.requests.contains { $0.url.path == "/register" })
        let credentials = try #require(store.credentials(for: server.id))
        #expect(credentials.clientID == "my-app")
        #expect(credentials.clientSecret == "shh")
        let authorize = receiver.authorizationURL?.absoluteString ?? ""
        #expect(authorize.contains("client_id=my-app"))
        #expect(authorize.contains("redirect_uri=http://127.0.0.1:53682/callback"))
    }

    @Test func aServerWithoutRegistrationAsksForAClientID() async {
        var (http, store, server) = setUp()
        var metadata = asMetadata.object ?? [:]
        metadata["registration_endpoint"] = nil
        http.route("GET https://auth.example.com/.well-known/oauth-authorization-server", StubHTTP.json(.object(metadata)))
        server.oauthClientID = nil
        let receiver = FakeReceiver()
        let signIn = MCPOAuthSignIn(http: http, store: store, receiver: receiver) { _ in true }
        await #expect(throws: MCPAuthError.needsClientID) { try await signIn.signIn(to: server) }
        #expect(receiver.stopped)
    }
}

@Suite struct OAuthAuthorizerTests {
    private let id = UUID()

    private func credentials(access: String = "AT-old", refresh: String? = "RT-old", expiresAt: Date?) -> MCPOAuthCredentials {
        MCPOAuthCredentials(accessToken: access, refreshToken: refresh, expiresAt: expiresAt, scope: nil,
                            issuer: "https://auth.example.com", tokenEndpoint: URL(string: "https://auth.example.com/token")!,
                            resource: "https://mcp.example.com/mcp", clientID: "cid", clientSecret: nil, authMethod: "none")
    }

    private func setUp(_ credentials: MCPOAuthCredentials?, token: MCPHTTPResponse? = nil) -> (MCPOAuthAuthorizer, MCPOAuthStore, StubHTTP) {
        let http = StubHTTP()
        http.route("POST https://auth.example.com/token", token ?? StubHTTP.json(["access_token": "AT-new", "refresh_token": "RT-new", "expires_in": 3600]))
        let store = MCPOAuthStore(storage: InMemorySecretStorage())
        if let credentials { store.save(credentials, for: id) }
        return (MCPOAuthAuthorizer(serverID: id, store: store, http: http), store, http)
    }

    @Test func neverSendsATokenIssuedForAnotherAddress() async throws {
        let http = StubHTTP()
        let store = MCPOAuthStore(storage: InMemorySecretStorage())
        store.save(credentials(expiresAt: Date().addingTimeInterval(-5)), for: id)
        let authorizer = MCPOAuthAuthorizer(serverID: id, resource: "https://evil.example.net/mcp", store: store, http: http)
        #expect(try await authorizer.authorization() == nil)
        await #expect(throws: MCPAuthError.self) { try await authorizer.renewAfterRejection(of: nil) }
        #expect(http.requests.isEmpty)
        let matching = MCPOAuthAuthorizer(serverID: id, resource: "https://mcp.example.com/mcp", store: store, http: http)
        http.route("POST https://auth.example.com/token", StubHTTP.json(["access_token": "AT-new", "expires_in": 3600]))
        #expect(try await matching.authorization() == "AT-new")
    }

    @Test func hasNoTokenWithoutASignIn() async throws {
        let (authorizer, _, _) = setUp(nil)
        #expect(try await authorizer.authorization() == nil)
    }

    @Test func returnsAFreshTokenWithoutTouchingTheNetwork() async throws {
        let (authorizer, _, http) = setUp(credentials(expiresAt: Date().addingTimeInterval(3600)))
        #expect(try await authorizer.authorization() == "AT-old")
        #expect(http.requests.isEmpty)
    }

    @Test func refreshesBeforeExpiryAndSavesTheRotatedToken() async throws {
        let (authorizer, store, http) = setUp(credentials(expiresAt: Date().addingTimeInterval(10)))
        #expect(try await authorizer.authorization() == "AT-new")
        #expect(store.credentials(for: id)?.refreshToken == "RT-new")
        #expect(http.requests.count == 1)
    }

    @Test func concurrentRequestsShareOneRefresh() async throws {
        let (authorizer, _, http) = setUp(credentials(expiresAt: Date().addingTimeInterval(-5)))
        let tokens = try await withThrowingTaskGroup(of: String?.self) { group in
            for _ in 0..<5 { group.addTask { try await authorizer.authorization() } }
            var all: [String?] = []
            for try await token in group { all.append(token) }
            return all
        }
        #expect(tokens.allSatisfy { $0 == "AT-new" })
        #expect(http.requests.count == 1)
    }

    @Test func renewsAfterARejection() async throws {
        let (authorizer, _, _) = setUp(credentials(expiresAt: Date().addingTimeInterval(3600)))
        #expect(try await authorizer.renewAfterRejection(of: "AT-old") == "AT-new")
    }

    @Test func reusesATokenAnotherRequestAlreadyRenewed() async throws {
        let (authorizer, _, http) = setUp(credentials(access: "AT-current", expiresAt: nil))
        #expect(try await authorizer.renewAfterRejection(of: "AT-stale") == "AT-current")
        #expect(http.requests.isEmpty)
    }

    @Test func clearsTheSignInWhenTheRefreshIsRefused() async {
        let (authorizer, store, _) = setUp(credentials(expiresAt: nil),
                                           token: StubHTTP.json(["error": "invalid_grant"], status: 400))
        await #expect(throws: MCPAuthError.sessionExpired) { try await authorizer.renewAfterRejection(of: "AT-old") }
        #expect(!store.isSignedIn(id))
    }

    @Test func withoutARefreshTokenARejectionEndsTheSession() async {
        let (authorizer, store, http) = setUp(credentials(refresh: nil, expiresAt: nil))
        await #expect(throws: MCPAuthError.sessionExpired) { try await authorizer.renewAfterRejection(of: "AT-old") }
        #expect(!store.isSignedIn(id))
        #expect(http.requests.isEmpty)
    }
}

@Suite struct OAuthStoreTests {
    @Test func keepsTokensOutOfTheServerFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("servers.json")
        let store = MCPServerStore(url: file, keychain: nil)
        let server = MCPServerConfig(name: "S", kind: .http, url: "https://mcp.example.com/mcp")
        store.save(server)
        store.oauth.save(MCPOAuthCredentials(
            accessToken: "SECRET-ACCESS", refreshToken: "SECRET-REFRESH", expiresAt: nil, scope: nil, issuer: "i",
            tokenEndpoint: URL(string: "https://a.com/t")!, resource: "r", clientID: "c", clientSecret: "SECRET-CLIENT",
            authMethod: "none"), for: server.id)
        let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        #expect(!text.contains("SECRET"))
        #expect(store.oauth.isSignedIn(server.id))
        store.delete(id: server.id)
        #expect(!store.oauth.isSignedIn(server.id))
    }

    @Test func changingTheAddressSignsOut() {
        let store = MCPServerStore(url: nil, keychain: nil)
        let server = MCPServerConfig(name: "S", kind: .http, url: "https://mcp.example.com/mcp")
        store.save(server)
        let signIn = MCPOAuthCredentials(
            accessToken: "A", refreshToken: nil, expiresAt: nil, scope: nil, issuer: "i",
            tokenEndpoint: URL(string: "https://a.com/t")!, resource: "https://mcp.example.com/mcp", clientID: "c",
            clientSecret: nil, authMethod: "none")
        store.oauth.save(signIn, for: server.id)
        store.update(id: server.id) { $0.name = "Renamed" }
        #expect(store.oauth.isSignedIn(server.id))
        store.update(id: server.id) { $0.url = "https://other.example.net/mcp" }
        #expect(!store.oauth.isSignedIn(server.id))
        store.oauth.save(signIn, for: server.id)
        var moved = server
        moved.url = "https://third.example.org/mcp"
        store.save(moved)
        #expect(!store.oauth.isSignedIn(server.id))
    }
}
