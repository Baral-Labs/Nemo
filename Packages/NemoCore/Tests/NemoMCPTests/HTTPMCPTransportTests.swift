import Foundation
import NemoAI
import Testing
@testable import NemoMCP

/// Answers requests in-process so the transport can be exercised without a real server.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status: Int = 200
        var headers: [String: String] = ["Content-Type": "application/json"]
        var body: String = ""
    }

    nonisolated(unsafe) static var reply = Reply()
    nonisolated(unsafe) private static var queue: [Reply] = []
    private static let lock = NSLock()
    nonisolated(unsafe) private static var captured: [URLRequest] = []

    static func requests() -> [URLRequest] { lock.withLock { captured } }
    static func reset(_ reply: Reply, then queued: [Reply] = []) {
        lock.withLock { captured = []; queue = queued }
        self.reply = reply
    }

    private static func nextReply() -> Reply {
        lock.withLock { queue.isEmpty ? reply : queue.removeFirst() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.withLock { Self.captured.append(request) }
        let reply = Self.nextReply()
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status,
                                       httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: Data(reply.body.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct HTTPMCPTransportTests {
    private func makeTransport(url: String = "https://example.com/mcp",
                               headers: [String: String] = [:],
                               authorizer: (any MCPRequestAuthorizer)? = nil) throws -> HTTPMCPTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let server = MCPServerConfig(name: "Stub", kind: .http, url: url, headers: headers)
        let store = MCPServerStore(url: nil, keychain: nil)
        store.save(server)
        return try HTTPMCPTransport(server: server, store: store, session: URLSession(configuration: configuration),
                                 authorizer: authorizer)
    }

    @Test func rejectsANonHTTPAddress() {
        #expect(throws: HTTPMCPTransport.Failure.self) { try makeTransport(url: "ftp://nope") }
    }

    @Test func deliversAJSONReply() async throws {
        StubProtocol.reset(.init(body: #"{"jsonrpc":"2.0","id":1,"result":{"ok":true}}"#))
        let transport = try makeTransport()
        let stream = try await transport.start()
        try await transport.send(MCP.request(id: .number(1), method: "ping", parameters: nil))
        var iterator = stream.makeAsyncIterator()
        let message = await iterator.next()
        #expect(message?["id"]?.int == 1)
        await transport.close()
    }

    @Test func deliversEventStreamReplies() async throws {
        let body = """
        event: message
        data: {"jsonrpc":"2.0","id":1,"result":{"first":true}}

        data: {"jsonrpc":"2.0","id":2,"result":{"second":true}}

        """
        StubProtocol.reset(.init(headers: ["Content-Type": "text/event-stream"], body: body))
        let transport = try makeTransport()
        let stream = try await transport.start()
        try await transport.send(MCP.request(id: .number(1), method: "ping", parameters: nil))
        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        let second = await iterator.next()
        #expect(first?["id"]?.int == 1)
        #expect(second?["id"]?.int == 2)
        await transport.close()
    }

    @Test func acceptsANotificationWithNoReply() async throws {
        StubProtocol.reset(.init(status: 202, headers: [:], body: ""))
        let transport = try makeTransport()
        _ = try await transport.start()
        try await transport.send(MCP.notification(method: "notifications/initialized", parameters: nil))
        await transport.close()
    }

    @Test func reportsAnHTTPFailure() async throws {
        StubProtocol.reset(.init(status: 500, body: "nope"))
        let transport = try makeTransport()
        _ = try await transport.start()
        await #expect(throws: HTTPMCPTransport.Failure.self) {
            try await transport.send(MCP.request(id: .number(1), method: "ping", parameters: nil))
        }
        await transport.close()
    }

    @Test func sendsTheSessionIDBackAndTheConfiguredHeaders() async throws {
        StubProtocol.reset(.init(headers: ["Content-Type": "application/json", "Mcp-Session-Id": "abc123"],
                                 body: #"{"jsonrpc":"2.0","id":1,"result":{}}"#))
        let transport = try makeTransport(headers: ["Authorization": "Bearer t"])
        let stream = try await transport.start()
        try await transport.send(MCP.request(id: .number(1), method: "ping", parameters: nil))
        var iterator = stream.makeAsyncIterator()
        _ = await iterator.next()
        try await transport.send(MCP.request(id: .number(2), method: "ping", parameters: nil))
        _ = await iterator.next()

        let requests = StubProtocol.requests()
        #expect(requests.count >= 2)
        #expect(requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        #expect(requests.first?.value(forHTTPHeaderField: "MCP-Protocol-Version") == MCP.protocolVersion)
        #expect(requests.last?.value(forHTTPHeaderField: "Mcp-Session-Id") == "abc123")
        await transport.close()
    }

    private func ping(_ transport: HTTPMCPTransport) async throws {
        try await transport.send(MCP.request(id: .number(1), method: "ping", parameters: nil))
    }

    private let ok = StubProtocol.Reply(body: #"{"jsonrpc":"2.0","id":1,"result":{}}"#)
    private let rejected = StubProtocol.Reply(
        status: 401, headers: ["WWW-Authenticate": #"Bearer resource_metadata="https://example.com/prm""#], body: "")

    @Test func aRejectedStaticCredentialStaysAnHTTPFailure() async throws {
        StubProtocol.reset(rejected)
        let transport = try makeTransport(headers: ["Authorization": "static"])
        _ = try await transport.start()
        await #expect(throws: HTTPMCPTransport.Failure.self) { try await ping(transport) }
        #expect(StubProtocol.requests().count == 1)
        await transport.close()
    }

    @Test func a401WithoutASignInAsksForOne() async throws {
        StubProtocol.reset(rejected)
        let transport = try makeTransport()
        _ = try await transport.start()
        do {
            try await ping(transport)
            Issue.record("Expected MCPAuthRequired")
        } catch let error as MCPAuthRequired {
            #expect(error.challenge?.resourceMetadata?.absoluteString == "https://example.com/prm")
        }
        #expect(StubProtocol.requests().count == 1)
        await transport.close()
    }

    @Test func attachesTheBearerTokenAndRetriesOnceAfterARefresh() async throws {
        StubProtocol.reset(rejected, then: [rejected, ok])
        let authorizer = FakeAuthorizer(tokens: ["old"], renewed: "new")
        let transport = try makeTransport(authorizer: authorizer)
        let stream = try await transport.start()
        try await ping(transport)
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next()?["id"]?.int == 1)
        let requests = StubProtocol.requests()
        #expect(requests.count == 2)
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer old")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer new")
        #expect(authorizer.renewals == 1)
        await transport.close()
    }

    @Test func aSecond401IsFinalAndDoesNotLoop() async throws {
        StubProtocol.reset(rejected)
        let authorizer = FakeAuthorizer(tokens: ["old"], renewed: "new")
        let transport = try makeTransport(authorizer: authorizer)
        _ = try await transport.start()
        await #expect(throws: MCPAuthRequired.self) { try await ping(transport) }
        #expect(StubProtocol.requests().count == 2)
        #expect(authorizer.renewals == 1)
        await transport.close()
    }

    @Test func anExpiredSignInSurfacesAsAuthRequired() async throws {
        StubProtocol.reset(rejected)
        let authorizer = FakeAuthorizer(tokens: ["old"], renewed: nil)
        let transport = try makeTransport(authorizer: authorizer)
        _ = try await transport.start()
        await #expect(throws: MCPAuthRequired.self) { try await ping(transport) }
        #expect(StubProtocol.requests().count == 1)
        await transport.close()
    }

    @Test func insufficientScopeAsksForANewSignIn() async throws {
        StubProtocol.reset(.init(status: 403, headers: ["WWW-Authenticate": #"Bearer error="insufficient_scope", scope="write""#], body: ""))
        let transport = try makeTransport(authorizer: FakeAuthorizer(tokens: ["old"], renewed: "new"))
        _ = try await transport.start()
        await #expect(throws: MCPAuthRequired.self) { try await ping(transport) }
        await transport.close()
    }

    @Test func neverSendsATokenToAnInsecureAddress() async throws {
        StubProtocol.reset(ok)
        let transport = try makeTransport(url: "http://example.com/mcp", authorizer: FakeAuthorizer(tokens: ["old"], renewed: "new"))
        _ = try await transport.start()
        try await ping(transport)
        #expect(StubProtocol.requests().first?.value(forHTTPHeaderField: "Authorization") == nil)
        await transport.close()
    }
}

final class FakeAuthorizer: MCPRequestAuthorizer, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String]
    private let renewed: String?
    private var count = 0

    init(tokens: [String], renewed: String?) {
        self.tokens = tokens
        self.renewed = renewed
    }

    var renewals: Int { lock.withLock { count } }

    func authorization() async throws -> String? { lock.withLock { tokens.first } }

    func renewAfterRejection(of rejected: String?) async throws -> String {
        lock.withLock { count += 1 }
        guard let renewed else { throw MCPAuthError.sessionExpired }
        lock.withLock { tokens = [renewed] }
        return renewed
    }
}
