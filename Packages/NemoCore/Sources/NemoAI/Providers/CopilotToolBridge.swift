#if os(macOS)
import Foundation
import Network
import NemoCore
import os
import Security

/// A private MCP endpoint on 127.0.0.1 through which GitHub Copilot calls Nemo's tools.
///
/// Copilot runs its own agent loop, so it can't hand tool calls back between turns the way other
/// providers do. Instead each prompt registers its tools here and passes the endpoint to
/// `session/new`; Copilot calls them over MCP, and Nemo runs them through its usual approvals.
///
/// Every request must carry the prompt's random bearer token, which only travels over Copilot's
/// stdin. Requests with an `Origin` header (from a browser) are refused.
actor CopilotToolBridge {
    static let shared = CopilotToolBridge()
    /// The MCP server name Copilot sees; `--available-tools`/`--allow-tool` refer to it.
    static let serverName = "nemo"

    typealias Handler = @Sendable (AIToolCall) async -> (result: String, isError: Bool)

    struct Endpoint: Sendable {
        let tools: [AIToolDefinition]
        let handler: Handler
    }

    private static let log = Logger(subsystem: AppIdentity.bundleIdentifier, category: "CopilotToolBridge")
    private static let maxRequestSize = 4 * 1024 * 1024
    private static let requestTimeout: Duration = .seconds(30)

    private let queue = DispatchQueue(label: "\(AppIdentity.bundleIdentifier).copilot-bridge")
    private var listener: NWListener?
    private var starting: Task<UInt16, Error>?
    private var endpoints: [String: Endpoint] = [:]

    /// Makes `tools` callable until ``unregister(_:)``. Returns the URL and token to give Copilot.
    func register(tools: [AIToolDefinition], handler: @escaping Handler) async throws -> (url: URL, token: String) {
        let port = try await start()
        let token = Self.makeToken()
        endpoints[token] = Endpoint(tools: tools, handler: handler)
        return (URL(string: "http://127.0.0.1:\(port)/mcp")!, token)
    }

    func unregister(_ token: String) {
        endpoints.removeValue(forKey: token)
    }

    /// The `mcpServers` entry for `session/new`.
    static func serverConfig(url: URL, token: String) -> JSONValue {
        ["type": "http", "name": .string(serverName), "url": .string(url.absoluteString),
         "headers": [["name": "Authorization", "value": .string("Bearer \(token)")]]]
    }

    // MARK: - Listener

    private func start() async throws -> UInt16 {
        if let starting {
            do { return try await starting.value } catch { self.starting = nil }
        }
        let task = Task { try await self.listen() }
        starting = task
        do {
            return try await task.value
        } catch {
            starting = nil
            throw error
        }
    }

    private func listen() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            Task { await self?.serve(connection) }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            listener.stateUpdateHandler = { [weak self] state in
                let resume: (Result<UInt16, Error>) -> Void = { result in
                    let first = resumed.withLock { done in defer { done = true }; return !done }
                    if first { continuation.resume(with: result) }
                }
                switch state {
                case .ready:
                    if let port = listener.port?.rawValue { resume(.success(port)) }
                    else { resume(.failure(AIError.unavailable("Couldn't open Nemo's tool endpoint for Copilot."))) }
                case .failed(let error):
                    resume(.failure(error))
                    Task { await self?.listenerFailed() }
                case .cancelled:
                    resume(.failure(CancellationError()))
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        self.listener = listener
        Self.log.info("Copilot tool bridge listening on port \(port)")
        return port
    }

    private func listenerFailed() {
        listener?.cancel()
        listener = nil
        starting = nil
    }

    // MARK: - Connections

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        Task {
            let timeout = Task {
                try await Task.sleep(for: Self.requestTimeout)
                connection.cancel()
            }
            let response: BridgeHTTPResponse
            if let request = await Self.readRequest(connection) {
                timeout.cancel()
                response = await respond(to: request)
            } else {
                timeout.cancel()
                response = .status(400)
            }
            connection.send(content: response.data, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private static func readRequest(_ connection: NWConnection) async -> BridgeHTTPRequest? {
        var buffer = Data()
        while true {
            let chunk: (Data?, Bool)
            do {
                chunk = try await withCheckedThrowingContinuation { continuation in
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                        if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: (data, isComplete)) }
                    }
                }
            } catch {
                return nil
            }
            if let data = chunk.0 { buffer.append(data) }
            switch BridgeHTTPRequest.parse(buffer, maxSize: maxRequestSize) {
            case .complete(let request): return request
            case .invalid: return nil
            case .incomplete: if chunk.1 { return nil }
            }
        }
    }

    private func respond(to request: BridgeHTTPRequest) async -> BridgeHTTPResponse {
        let token = request.bearerToken
        let endpoint = token.flatMap { endpoints[$0] }
        return await Self.response(for: request, endpoint: endpoint)
    }

    // MARK: - MCP

    /// The reply to one HTTP request. `endpoint` is the one its bearer token unlocks, if any.
    static func response(for request: BridgeHTTPRequest, endpoint: Endpoint?) async -> BridgeHTTPResponse {
        if request.headers["origin"] != nil { return .status(403) }
        guard request.path == "/mcp" || request.path.hasPrefix("/mcp?") else { return .status(404) }
        guard request.method == "POST" else { return .status(405) }
        guard let endpoint else { return .status(401) }
        guard let message = JSONValue.parse(String(decoding: request.body, as: UTF8.self)), message.object != nil else {
            return .json(["jsonrpc": "2.0", "id": .null, "error": ["code": -32700, "message": "Parse error"]])
        }
        // Notifications and responses need no reply.
        guard let id = message["id"], let method = message["method"]?.string else { return .status(202) }
        let params = message["params"] ?? [:]
        let result: JSONValue
        switch method {
        case "initialize":
            result = ["protocolVersion": params["protocolVersion"] ?? "2025-06-18",
                      "capabilities": ["tools": ["listChanged": false]],
                      "serverInfo": ["name": .string(serverName), "version": "1.0"]]
        case "ping":
            result = [:]
        case "tools/list":
            result = ["tools": .array(endpoint.tools.map { tool in
                ["name": .string(tool.name), "description": .string(tool.description), "inputSchema": tool.parameters]
            })]
        case "tools/call":
            let name = params["name"]?.string ?? ""
            let arguments = params["arguments"].flatMap { $0.object != nil ? $0 : nil } ?? [:]
            let outcome: (result: String, isError: Bool)
            if endpoint.tools.contains(where: { $0.name == name }) {
                outcome = await endpoint.handler(AIToolCall(id: "copilot_\(UUID().uuidString.prefix(12))", name: name,
                                                            arguments: arguments.jsonString))
            } else {
                outcome = ("Unknown tool “\(name)”.", true)
            }
            result = ["content": [["type": "text", "text": .string(outcome.result)]], "isError": .bool(outcome.isError)]
        default:
            return .json(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]])
        }
        return .json(["jsonrpc": "2.0", "id": id, "result": result])
    }

    static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// The parts of an HTTP/1.1 request the bridge needs.
struct BridgeHTTPRequest: Sendable, Equatable {
    enum ParseResult: Equatable {
        case incomplete
        case invalid
        case complete(BridgeHTTPRequest)
    }

    var method: String
    var path: String
    /// Lowercased names.
    var headers: [String: String]
    var body: Data

    var bearerToken: String? {
        guard let value = headers["authorization"], value.lowercased().hasPrefix("bearer ") else { return nil }
        let token = value.dropFirst("bearer ".count).trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }

    static func parse(_ data: Data, maxSize: Int) -> ParseResult {
        if data.count > maxSize { return .invalid }
        guard let end = data.firstRange(of: Data("\r\n\r\n".utf8)) else {
            return data.count > 16 * 1024 ? .invalid : .incomplete
        }
        let head = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { return .invalid }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .invalid }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"] != nil { return .invalid }
        let length = headers["content-length"].map { Int($0) } ?? 0
        guard let length, length >= 0, length <= maxSize else { return .invalid }
        let bodyStart = end.upperBound
        guard data.distance(from: bodyStart, to: data.endIndex) >= length else { return .incomplete }
        let body = data[bodyStart..<data.index(bodyStart, offsetBy: length)]
        return .complete(BridgeHTTPRequest(method: String(requestLine[0]), path: String(requestLine[1]),
                                           headers: headers, body: Data(body)))
    }
}

struct BridgeHTTPResponse: Sendable, Equatable {
    var status: Int
    var body: Data
    var contentType: String?

    static func status(_ code: Int) -> BridgeHTTPResponse { BridgeHTTPResponse(status: code, body: Data()) }
    static func json(_ value: JSONValue) -> BridgeHTTPResponse {
        BridgeHTTPResponse(status: 200, body: Data(value.jsonString.utf8), contentType: "application/json")
    }

    var data: Data {
        let reason = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                      404: "Not Found", 405: "Method Not Allowed"][status] ?? "Error"
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if let contentType { head += "Content-Type: \(contentType)\r\n" }
        if status == 405 { head += "Allow: POST\r\n" }
        return Data((head + "\r\n").utf8) + body
    }
}
#endif
