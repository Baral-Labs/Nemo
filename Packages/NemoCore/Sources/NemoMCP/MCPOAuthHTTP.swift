import Foundation
import NemoAI

/// Which URLs OAuth is allowed to talk to.
///
/// Discovery follows URLs a server hands us, so every one is checked before a request is made:
/// https only (plain http is allowed for the local machine, which is how developers run servers),
/// and never a link-local address, where cloud metadata services live.
public enum MCPURLPolicy {
    public static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else { return false }
        guard url.user == nil, url.password == nil else { return false }
        if isLinkLocal(host) { return false }
        switch scheme {
        case "https": return true
        case "http": return isLoopback(host)
        default: return false
        }
    }

    public static func isLoopback(_ host: String) -> Bool {
        let host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return host == "localhost" || host.hasSuffix(".localhost") || host == "127.0.0.1" || host == "::1"
    }

    static func isLinkLocal(_ host: String) -> Bool {
        let host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return host.hasPrefix("169.254.") || host.hasPrefix("fe80:") || host == "fd00:ec2::254"
    }

    /// `scheme://host:port`, lowercased, so two URLs can be compared by origin.
    public static func origin(of url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : 0)
        return "\(scheme)://\(host):\(port)"
    }

    public static func sameOrigin(_ a: URL, _ b: URL) -> Bool { origin(of: a) == origin(of: b) }

    /// The URL a protected resource is identified by (RFC 8707): no fragment, no trailing slash.
    public static func canonicalResource(_ url: URL) -> String? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.fragment = nil
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        if components.path.hasSuffix("/") { components.path.removeLast() }
        return components.string
    }
}

/// An outgoing OAuth request. Kept free of `URLRequest` so tests can stub the whole exchange.
public struct MCPHTTPRequest: Sendable, Equatable {
    public var url: URL
    public var method: String
    public var headers: [String: String]
    public var body: Data?

    public init(url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
    }
}

public struct MCPHTTPResponse: Sendable, Equatable {
    public var status: Int
    /// Header names are lowercased.
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { $1 })
        self.body = body
    }

    public var json: JSONValue? {
        guard let value = JSONValue.parse(String(decoding: body, as: UTF8.self)), value.object != nil else { return nil }
        return value
    }
    public var isSuccess: Bool { (200..<300).contains(status) }
}

extension JSONValue {
    /// The string elements of an array member, ignoring anything else.
    func strings(_ key: String) -> [String] { self[key]?.array?.compactMap(\.string) ?? [] }
}

/// Sends one OAuth request. Stubbed in tests; the app uses `URLSessionMCPHTTPClient`.
public protocol MCPHTTPClient: Sendable {
    func send(_ request: MCPHTTPRequest) async throws -> MCPHTTPResponse
}

/// Refuses redirects that leave the origin or downgrade to plain http, so a credential or a request
/// body is never forwarded somewhere the user didn't approve.
final class MCPRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let from = task.originalRequest?.url, let to = request.url,
              MCPURLPolicy.isAllowed(to), MCPURLPolicy.sameOrigin(from, to) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

public struct URLSessionMCPHTTPClient: MCPHTTPClient {
    private let session: URLSession
    private let maxBytes: Int

    public init(session: URLSession? = nil, maxBytes: Int = 1_000_000) {
        self.session = session ?? Self.defaultSession
        self.maxBytes = maxBytes
    }

    static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration, delegate: MCPRedirectGuard(), delegateQueue: nil)
    }()

    public func send(_ request: MCPHTTPRequest) async throws -> MCPHTTPResponse {
        guard MCPURLPolicy.isAllowed(request.url) else { throw MCPAuthError.insecureURL(request.url) }
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        let (bytes, response) = try await session.bytes(for: urlRequest)
        guard let http = response as? HTTPURLResponse else { throw MCPAuthError.invalidResponse }
        var body = Data()
        for try await byte in bytes {
            body.append(byte)
            if body.count > maxBytes { throw MCPAuthError.invalidResponse }
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String { headers[key] = value }
        }
        return MCPHTTPResponse(status: http.statusCode, headers: headers, body: body)
    }
}
