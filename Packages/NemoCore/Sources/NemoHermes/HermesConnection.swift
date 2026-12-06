import Foundation

public struct HermesHeader: Equatable, Sendable {
    public let name: String
    public let value: String
    public init(name: String, value: String) { self.name = name; self.value = value }
}

public enum HermesAuthentication: Sendable {
    /// The initial password is saved only after successful sign-in; pass nil to use the store.
    case password(username: String, password: String?, credentialKey: String)
    case open
}

struct HermesHeaders: Sendable {
    static let sessionTokenName = "X-Hermes-Session-Token"
    private static let reserved: Set<String> = [
        "host", "connection", "upgrade", "content-length", "transfer-encoding", "te", "trailer",
        "keep-alive", "proxy-connection", "proxy-authorization", "cookie", "origin", "x-forwarded-prefix",
        "x-hermes-session-token"
    ]
    let values: [HermesHeader]

    init(_ headers: [HermesHeader]) throws {
        let allowed = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        for header in headers {
            let name = header.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let scheme = header.value.split(whereSeparator: \.isWhitespace).first?.lowercased()
            guard !name.isEmpty, name.unicodeScalars.allSatisfy({ allowed.contains($0) }),
                  header.value.rangeOfCharacter(from: .newlines) == nil,
                  !Self.reserved.contains(name), !name.hasPrefix("sec-websocket-"),
                  !(name == "authorization" && scheme == "bearer") else { throw HermesError.invalidHeader }
        }
        values = headers
    }

    func applied(to original: URLRequest) -> URLRequest {
        var request = original
        for header in values {
            let name = header.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if request.value(forHTTPHeaderField: name) == nil {
                request.setValue(header.value.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: name)
            }
        }
        return request
    }
}

/// Refusing redirects prevents forwarding proxy credentials, cookies or page tokens elsewhere.
private final class HermesRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// One connection owns one ephemeral cookie session and shares sign-in across its callers.
@MainActor public final class HermesConnection {
    public let address: URL
    public private(set) var serverVersion: String?
    public private(set) var serverInstallID: String?
    public private(set) var servesWebapp = false
    private let expectedInstallID: String?
    private let headers: HermesHeaders
    private let store: any HermesCredentialStore
    private var auth: HermesAuthentication
    private let session: URLSession
    private let redirectGuard = HermesRedirectGuard()
    private var pageToken: String?
    private var signedIn = false
    private var epoch = 0
    private var signInTask: Task<Void, Error>?
    private var retired = false
    private var gateways: [String: HermesGateway] = [:]

    public init(address: URL, authentication: HermesAuthentication, expectedInstallID: String? = nil,
                headers: [HermesHeader] = [], credentialStore: any HermesCredentialStore = HermesKeychainCredentialStore(),
                configuration: URLSessionConfiguration = .ephemeral) throws {
        guard let components = URLComponents(url: address, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              components.host?.isEmpty == false, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/" else { throw HermesError.invalidAddress }
        self.address = address
        self.auth = authentication
        self.expectedInstallID = expectedInstallID
        self.headers = try HermesHeaders(headers)
        self.store = credentialStore
        let config = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: config)
    }

    /// Reuse a gateway per profile; pass nil for the shared Dashboard socket.
    public func gateway(profile: String? = nil, options: HermesGateway.Options = .init()) -> HermesGateway {
        let key = profile ?? ""
        if let gateway = gateways[key] { return gateway }
        let gateway = HermesGateway(connection: self, profile: profile, options: options)
        gateways[key] = gateway
        return gateway
    }

    public func signIn() async throws {
        guard !retired else { throw HermesError.stale }
        if signedIn { return }
        let task: Task<Void, Error>
        if let existing = signInTask { task = existing }
        else {
            task = Task { @MainActor in
                defer { self.signInTask = nil }
                try await self.performSignIn()
            }
            signInTask = task
        }
        try await task.value
        guard !retired else { throw HermesError.stale }
    }

    private func performSignIn() async throws {
        pageToken = nil
        let status = try await decodeDirect(.status, useToken: false)
        try checkCurrent()
        serverVersion = status["version"].text
        if let version = serverVersion, !HermesCompatibility.isSupported(version) { throw HermesError.outdated(version) }
        try checkInstall(status)
        guard let required = status["auth_required"].flag else { throw HermesError.unsupported }
        var verifiedCredential: (password: String, key: String, username: String)?
        switch (required, auth) {
        case (false, .open):
            let page = try await direct(.dashboardPage, useToken: false)
            guard let token = HermesREST.pageToken(in: page) else {
                throw HermesREST.withholdsPageToken(page) ? HermesError.gatewayListener : HermesError.unsupported
            }
            pageToken = token
            _ = try await decodeDirect(.profilesActive)
        case (true, .password(let username, let initialPassword, let key)):
            guard status["auth_providers"].list?.contains(.string("basic")) == true else {
                throw HermesError.browserSignInRequired
            }
            guard let password = try initialPassword ?? store.string(for: key), !username.isEmpty, !password.isEmpty
            else { throw HermesError.signInChanged }
            _ = try await decodeDirect(.login(username: username, password: password), useToken: false)
            let identity = try await decodeDirect(.identity)
            guard identity["provider"].text == "basic" else { throw HermesError.wrongIdentity }
            try checkCurrent()
            verifiedCredential = (password, key, username)
        default: throw HermesError.signInChanged
        }
        try checkCurrent()
        servesWebapp = false
        if status["install_id"].text?.isEmpty != false {
            let authenticatedStatus = try await decodeDirect(.status)
            try checkInstall(authenticatedStatus)
            servesWebapp = authenticatedStatus["install_id"].text?.isEmpty == false
        }
        try checkCurrent()
        if let credential = verifiedCredential {
            // Commit only after all host and identity checks succeeded.
            try store.set(credential.password, for: credential.key)
            auth = .password(username: credential.username, password: nil, credentialKey: credential.key)
        }
        signedIn = true
        epoch += 1
    }

    private func checkInstall(_ status: HermesJSON) throws {
        let id = status["install_id"].text.flatMap { $0.isEmpty ? nil : $0 }
        if let expectedInstallID, let id, expectedInstallID != id { throw HermesError.differentHost }
        // Also fence re-authentication to the first successfully observed installation.
        if let serverInstallID, let id, serverInstallID != id { throw HermesError.differentHost }
        if let id { serverInstallID = id }
    }

    public func data(_ route: HermesREST) async throws -> Data {
        try await signIn()
        let sentEpoch = epoch
        do { return try await direct(route) }
        catch HermesError.rejected(401) {
            try checkCurrent()
            if epoch == sentEpoch, signedIn { signedIn = false; pageToken = nil }
            try await signIn()
            try Task.checkCancellation()
            return try await direct(route)
        }
    }

    public func gatewayUpgrade(profile: String? = nil) async throws -> URLRequest {
        try await signIn()
        let pass: HermesREST.UpgradePass
        if pageToken != nil {
            _ = try await data(.profilesActive)
            guard let token = pageToken else { throw HermesError.stale }
            pass = .pageToken(token)
        } else {
            let body = try await data(profile.map { .profileTicket($0) } ?? .ticket)
            let ticket = try JSONDecoder().decode(HermesJSON.self, from: body)
            guard let value = ticket["ticket"].text, !value.isEmpty else { throw HermesError.unsupported }
            pass = .ticket(value)
        }
        return headers.applied(to: try HermesREST.gatewayUpgrade(base: address, pass: pass))
    }

    public func retire() {
        retired = true
        signedIn = false
        pageToken = nil
        signInTask?.cancel()
        for gateway in gateways.values { gateway.close() }
        gateways.removeAll()
        session.invalidateAndCancel()
    }

    func nativeSocket(_ request: URLRequest) -> any HermesSocket {
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 16 * 1024 * 1024
        task.resume()
        return HermesNativeSocket(task: task)
    }

    private func decodeDirect(_ route: HermesREST, useToken: Bool = true) async throws -> HermesJSON {
        try JSONDecoder().decode(HermesJSON.self, from: await direct(route, useToken: useToken))
    }

    private func direct(_ route: HermesREST, useToken: Bool = true) async throws -> Data {
        try checkCurrent()
        var request = headers.applied(to: try route.request(base: address))
        if useToken, let pageToken { request.setValue(pageToken, forHTTPHeaderField: HermesHeaders.sessionTokenName) }
        if case .status = route, !useToken { request.httpShouldHandleCookies = false }
        // URLSession's ephemeral jar owns the password session. Applying its matching
        // cookies explicitly also makes custom URLProtocol transports behave like HTTP.
        let configuration = session.configuration
        if request.httpShouldHandleCookies, configuration.httpShouldSetCookies, let url = request.url,
           let cookies = configuration.httpCookieStorage?.cookies(for: url), !cookies.isEmpty {
            for (name, value) in HTTPCookie.requestHeaderFields(with: cookies) {
                request.setValue(value, forHTTPHeaderField: name)
            }
        }
        let (body, response) = try await session.data(for: request, delegate: redirectGuard)
        try checkCurrent()
        guard let http = response as? HTTPURLResponse else { throw HermesError.transport }
        if request.httpShouldHandleCookies, configuration.httpShouldSetCookies, let url = request.url,
           let storage = configuration.httpCookieStorage {
            var fields: [String: String] = [:]
            for (name, value) in http.allHeaderFields {
                if let name = name as? String, let value = value as? String { fields[name] = value }
            }
            storage.setCookies(HTTPCookie.cookies(withResponseHeaderFields: fields, for: url), for: url, mainDocumentURL: url)
        }
        guard (200..<300).contains(http.statusCode) else { throw HermesError.rejected(http.statusCode) }
        return body
    }

    private func checkCurrent() throws { if retired { throw HermesError.stale } }
}
