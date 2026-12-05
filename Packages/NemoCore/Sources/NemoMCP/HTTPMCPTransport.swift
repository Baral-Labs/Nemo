import Foundation
import NemoAI
import OSLog

/// Talks to a remote MCP server over the streamable-HTTP transport.
///
/// Each message is a POST. The server answers either with one JSON object or with an event stream
/// carrying several, and both forms are fed into the same message stream the client reads.
public final class HTTPMCPTransport: MCPTransport, @unchecked Sendable {
    public enum Failure: LocalizedError {
        case badURL(String)
        case http(Int)

        public var errorDescription: String? {
            switch self {
            case .badURL(let url): "“\(url)” isn't a valid address."
            case .http(401), .http(403): "The server rejected Nemo's credentials."
            case .http(let code): "The server returned HTTP \(code)."
            }
        }
    }

    private let url: URL
    private let headers: [String: String]
    private let session: URLSession
    private let authorizer: (any MCPRequestAuthorizer)?
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Nemo", category: "mcp")

    private let lock = NSLock()
    private var continuation: AsyncStream<JSONValue>.Continuation?
    private var sessionID: String?
    private var readers: [Task<Void, Never>] = []
    private var isClosed = false

    /// Redirects off the server's origin are refused, so a bearer token can't be forwarded elsewhere.
    private static let defaultSession = URLSession(configuration: .ephemeral, delegate: MCPRedirectGuard(), delegateQueue: nil)

    /// - Parameter authorizer: supplies OAuth bearer tokens. By default one is built from the store's
    ///   OAuth credentials, unless the server's own headers already carry an `Authorization`.
    public init(server: MCPServerConfig, store: MCPServerStore, session: URLSession? = nil,
                authorizer: (any MCPRequestAuthorizer)? = nil) throws {
        guard let url = URL(string: server.url), url.scheme?.hasPrefix("http") == true else {
            throw Failure.badURL(server.url)
        }
        self.url = url
        let headers = store.resolvedHeaders(for: server)
        self.headers = headers
        self.session = session ?? Self.defaultSession
        let hasStaticAuthorization = headers.keys.contains { $0.lowercased() == "authorization" }
        // A bearer token is only ever attached to an https (or loopback) address.
        if hasStaticAuthorization || !MCPURLPolicy.isAllowed(url) {
            self.authorizer = nil
        } else {
            self.authorizer = authorizer ?? MCPOAuthAuthorizer(
                serverID: server.id, resource: MCPURLPolicy.canonicalResource(url), store: store.oauth, http: URLSessionMCPHTTPClient())
        }
    }

    public func start() async throws -> AsyncStream<JSONValue> {
        let (stream, continuation) = AsyncStream<JSONValue>.makeStream()
        lock.withLock { self.continuation = continuation }
        return stream
    }

    public func send(_ message: JSONValue) async throws {
        var token = try await authorizer?.authorization()
        var (bytes, http) = try await post(message, token: token)

        if http.statusCode == 401, let authorizer {
            let challenge = Self.challenge(http)
            for try await _ in bytes {}
            guard token != nil else { throw MCPAuthRequired(challenge: challenge, message: "Sign-in required.") }
            // One renewal and one retry; a second rejection is final, so this can't loop.
            do {
                token = try await authorizer.renewAfterRejection(of: token)
            } catch MCPAuthError.sessionExpired {
                throw MCPAuthRequired(challenge: challenge, message: "The sign-in expired. Sign in again.")
            }
            (bytes, http) = try await post(message, token: token)
            if http.statusCode == 401 {
                let retryChallenge = Self.challenge(http) ?? challenge
                for try await _ in bytes {}
                throw MCPAuthRequired(challenge: retryChallenge, message: "The server rejected the sign-in. Sign in again.")
            }
        }
        if http.statusCode == 403, authorizer != nil, Self.challenge(http)?.error == "insufficient_scope" {
            let challenge = Self.challenge(http)
            for try await _ in bytes {}
            throw MCPAuthRequired(challenge: challenge, message: "The server wants more access. Sign in again.")
        }

        if let id = http.value(forHTTPHeaderField: "Mcp-Session-Id") {
            lock.withLock { sessionID = id }
        }
        guard (200..<300).contains(http.statusCode) else {
            // Drain so the connection can be reused rather than left half-read.
            for try await _ in bytes {}
            throw Failure.http(http.statusCode)
        }
        // 202 means "accepted, nothing to say" — the usual answer to a notification.
        guard http.statusCode != 202 else { return }

        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        // Read the answer in the background so several requests can be in flight at once.
        let reader = Task { [weak self] in
            guard let self else { return }
            if contentType.contains("text/event-stream") {
                await readEvents(bytes)
            } else {
                await readJSON(bytes)
            }
        }
        lock.withLock {
            readers.removeAll { $0.isCancelled }
            readers.append(reader)
        }
    }

    private func post(_ message: JSONValue, token: String?) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(MCP.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let id = lock.withLock({ sessionID }) {
            request.setValue(id, forHTTPHeaderField: "Mcp-Session-Id")
        }
        request.httpBody = Data(message.jsonString.utf8)

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.http(0) }
        return (bytes, http)
    }

    private static func challenge(_ response: HTTPURLResponse) -> WWWAuthenticate? {
        response.value(forHTTPHeaderField: "WWW-Authenticate").flatMap(WWWAuthenticate.parse)
    }

    public func close() async {
        let (continuation, readers, id) = lock.withLock {
            let state = (self.continuation, self.readers, self.sessionID)
            isClosed = true
            self.continuation = nil
            self.readers = []
            return state
        }
        for reader in readers { reader.cancel() }
        continuation?.finish()
        guard let id else { return }

        // Ask the server to forget the session; a failure here isn't worth reporting.
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue(id, forHTTPHeaderField: "Mcp-Session-Id")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let token = try? await authorizer?.authorization() { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        _ = try? await session.data(for: request)
    }

    // MARK: - Reading

    private func readEvents(_ bytes: URLSession.AsyncBytes) async {
        // Split the lines by hand: `AsyncBytes.lines` drops the blank lines that end an SSE event.
        var data = ""
        var line = Data()

        func take(_ raw: Data) {
            guard var text = String(data: raw, encoding: .utf8) else { return }
            if text.hasSuffix("\r") { text.removeLast() }
            if text.isEmpty {
                emit(data)
                data = ""
            } else if text.hasPrefix("data:") {
                let piece = text.dropFirst(5).trimmingCharacters(in: .whitespaces)
                data += data.isEmpty ? piece : "\n" + piece
            }
            // Other fields (event:, id:, retry:) carry nothing Nemo needs.
        }

        do {
            for try await byte in bytes {
                guard byte != UInt8(ascii: "\n") else {
                    take(line)
                    line.removeAll(keepingCapacity: true)
                    continue
                }
                line.append(byte)
                // A line this long is a runaway server, not a message Nemo can use.
                if line.count > 8 * 1024 * 1024 { line.removeAll(keepingCapacity: false) }
            }
        } catch {
            log.debug("An MCP event stream ended: \(error.localizedDescription, privacy: .public)")
        }
        take(line)
        emit(data)
    }

    private func readJSON(_ bytes: URLSession.AsyncBytes) async {
        var data = Data()
        do {
            for try await byte in bytes { data.append(byte) }
        } catch {
            return
        }
        guard let text = String(data: data, encoding: .utf8) else { return }
        emit(text)
    }

    /// Yields one message, ignoring anything that isn't JSON so a stray comment can't break things.
    private func emit(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = JSONValue.parse(trimmed) else { return }
        lock.withLock { continuation }?.yield(value)
    }
}
