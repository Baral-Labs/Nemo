import Foundation
import NemoAI
import Testing

@testable import NemoMCP

/// A transport that answers in-process, so the client can be tested without launching anything.
private final class FakeTransport: MCPTransport, @unchecked Sendable {
    typealias Responder = @Sendable (JSONValue) -> [JSONValue]

    private let lock = NSLock()
    private var continuation: AsyncStream<JSONValue>.Continuation?
    private var sent: [JSONValue] = []
    private var closed = false
    private let responder: Responder

    init(responder: @escaping Responder) { self.responder = responder }

    var sentMessages: [JSONValue] { lock.withLock { sent } }
    var isClosed: Bool { lock.withLock { closed } }

    func start() async throws -> AsyncStream<JSONValue> {
        let (stream, continuation) = AsyncStream<JSONValue>.makeStream()
        lock.withLock { self.continuation = continuation }
        return stream
    }

    func send(_ message: JSONValue) async throws {
        let continuation = lock.withLock { () -> AsyncStream<JSONValue>.Continuation? in
            sent.append(message)
            return self.continuation
        }
        for reply in responder(message) { continuation?.yield(reply) }
    }

    func close() async {
        let continuation = lock.withLock { () -> AsyncStream<JSONValue>.Continuation? in
            closed = true
            return self.continuation
        }
        continuation?.finish()
    }

    /// Ends the stream without being asked, the way a crashed server would.
    func drop() {
        lock.withLock { continuation }?.finish()
    }
}

private func handshake(_ message: JSONValue) -> [JSONValue]? {
    guard message["method"]?.string == "initialize", let id = message["id"] else { return nil }
    return [["jsonrpc": "2.0", "id": id,
             "result": ["protocolVersion": "2025-06-18", "serverInfo": ["name": "Test", "version": "1.0"]]]]
}

@Suite("MCP client")
struct MCPClientTests {
    @Test("Connecting performs the handshake and reports the server")
    func connect() async throws {
        let transport = FakeTransport { handshake($0) ?? [] }
        let client = MCPClient(transport: transport)
        let info = try await client.connect()
        #expect(info.name == "Test")
        #expect(info.version == "1.0")
        #expect(await client.currentState.isConnected)
        // The spec requires the initialized notification after a successful handshake.
        #expect(transport.sentMessages.contains { $0["method"]?.string == "notifications/initialized" })
    }

    @Test("Tool pages are followed to the end")
    func listToolsPaginates() async throws {
        let transport = FakeTransport { message in
            if let reply = handshake(message) { return reply }
            guard message["method"]?.string == "tools/list", let id = message["id"] else { return [] }
            if message["params"]?["cursor"]?.string == "page2" {
                return [["jsonrpc": "2.0", "id": id, "result": ["tools": [["name": "second"]]]]]
            }
            return [["jsonrpc": "2.0", "id": id,
                     "result": ["tools": [["name": "first"]], "nextCursor": "page2"]]]
        }
        let client = MCPClient(transport: transport)
        try await client.connect()
        let tools = try await client.listTools()
        #expect(tools.map(\.name) == ["first", "second"])
    }

    @Test("A cursor that never advances stops the paging instead of looping")
    func listToolsStuckCursor() async throws {
        let transport = FakeTransport { message in
            if let reply = handshake(message) { return reply }
            guard let id = message["id"] else { return [] }
            return [["jsonrpc": "2.0", "id": id,
                     "result": ["tools": [["name": "same"]], "nextCursor": "always"]]]
        }
        let client = MCPClient(transport: transport)
        try await client.connect()
        let tools = try await client.listTools()
        // The second page repeats the first cursor, so paging stops there.
        #expect(tools.count == 2)
    }

    @Test("A JSON-RPC error on tools/call is thrown, not swallowed")
    func callToolError() async throws {
        let transport = FakeTransport { message in
            if let reply = handshake(message) { return reply }
            guard let id = message["id"] else { return [] }
            return [["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "Unknown tool"]]]
        }
        let client = MCPClient(transport: transport)
        try await client.connect()
        await #expect(throws: MCP.Failure(code: -32602, message: "Unknown tool")) {
            try await client.callTool("nope", arguments: .object([:]))
        }
    }

    @Test("A server that dies mid-call fails the caller instead of hanging")
    func transportDropFailsPendingCalls() async throws {
        let transport = FakeTransport { handshake($0) ?? [] }
        let client = MCPClient(transport: transport)
        try await client.connect()

        let call = Task { try await client.callTool("slow", arguments: .object([:])) }
        // Give the request time to be registered, then pull the rug out.
        try await Task.sleep(for: .milliseconds(50))
        transport.drop()

        await #expect(throws: (any Error).self) { try await call.value }
        #expect(!(await client.currentState.isConnected))
    }

    @Test("An unanswered request fails on its own timeout")
    func requestTimeout() async throws {
        let transport = FakeTransport { handshake($0) ?? [] }
        let client = MCPClient(transport: transport, requestTimeout: .milliseconds(100))
        try await client.connect()
        await #expect(throws: (any Error).self) {
            try await client.callTool("slow", arguments: .object([:]))
        }
    }

    @Test("A failed handshake closes the transport rather than leaving it half-open")
    func failedHandshakeCleansUp() async {
        let transport = FakeTransport { message in
            guard let id = message["id"] else { return [] }
            return [["jsonrpc": "2.0", "id": id, "error": ["code": -1, "message": "No"]]]
        }
        let client = MCPClient(transport: transport)
        await #expect(throws: (any Error).self) { try await client.connect() }
        #expect(transport.isClosed)
        #expect(!(await client.currentState.isConnected))
    }

    @Test("A request from the server gets a method-not-found answer")
    func answersServerRequests() async throws {
        let transport = FakeTransport { message in
            guard let reply = handshake(message) else { return [] }
            return reply + [["jsonrpc": "2.0", "id": 99, "method": "sampling/createMessage"]]
        }
        let client = MCPClient(transport: transport)
        try await client.connect()
        try await Task.sleep(for: .milliseconds(50))
        let answer = transport.sentMessages.first { $0["id"]?.int == 99 }
        #expect(answer?["error"]?["code"]?.int == -32601)
    }
}
