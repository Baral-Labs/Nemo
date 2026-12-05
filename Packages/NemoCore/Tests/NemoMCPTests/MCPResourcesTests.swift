import Foundation
import NemoAgent
import NemoAI
import Testing

@testable import NemoMCP

private final class Transport: MCPTransport, @unchecked Sendable {
    typealias Responder = @Sendable (String, JSONValue) -> JSONValue?

    private let lock = NSLock()
    private var continuation: AsyncStream<JSONValue>.Continuation?
    private var methods: [String] = []
    private let capabilities: JSONValue
    private let responder: Responder

    init(capabilities: JSONValue, responder: @escaping Responder) {
        self.capabilities = capabilities
        self.responder = responder
    }

    var calls: [String] { lock.withLock { methods } }

    func start() async throws -> AsyncStream<JSONValue> {
        let (stream, continuation) = AsyncStream<JSONValue>.makeStream()
        lock.withLock { self.continuation = continuation }
        return stream
    }

    func send(_ message: JSONValue) async throws {
        guard let method = message["method"]?.string, let id = message["id"] else { return }
        let continuation = lock.withLock { () -> AsyncStream<JSONValue>.Continuation? in
            methods.append(method)
            return self.continuation
        }
        let result: JSONValue
        if method == "initialize" {
            result = ["protocolVersion": "2025-06-18", "serverInfo": ["name": "Docs", "version": "1"], "capabilities": capabilities]
        } else if let custom = responder(method, message["params"] ?? .object([:])) {
            result = custom
        } else {
            continuation?.yield(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "no such method"]])
            return
        }
        continuation?.yield(["jsonrpc": "2.0", "id": id, "result": result])
    }

    func push(_ method: String) {
        lock.withLock { continuation }?.yield(["jsonrpc": "2.0", "method": .string(method)])
    }

    func close() async { lock.withLock { continuation }?.finish() }
}

private func connected(_ capabilities: JSONValue, responder: @escaping Transport.Responder) async throws -> (MCPClient, Transport) {
    let transport = Transport(capabilities: capabilities, responder: responder)
    let client = MCPClient(transport: transport)
    _ = try await client.connect()
    return (client, transport)
}

@Suite("MCP resources")
struct MCPResourcesTests {
    @Test("Resource pages are followed to the end")
    func listPaginates() async throws {
        let (client, _) = try await connected(["resources": [:]]) { method, params in
            guard method == "resources/list" else { return nil }
            if params["cursor"]?.string == "p2" { return ["resources": [["uri": "file:///b", "name": "b"]]] }
            return ["resources": [["uri": "file:///a", "name": "a"]], "nextCursor": "p2"]
        }
        let resources = try await client.listResources()
        #expect(resources.map(\.uri) == ["file:///a", "file:///b"])
    }

    @Test("A cursor that never advances can't loop forever")
    func stuckCursor() async throws {
        let (client, transport) = try await connected(["resources": [:]]) { method, _ in
            method == "resources/list" ? ["resources": [["uri": "x://1", "name": "n"]], "nextCursor": "same"] : nil
        }
        _ = try await client.listResources()
        #expect(transport.calls.filter { $0 == "resources/list" }.count <= 3)
    }

    @Test("Capabilities the server didn't advertise are never called")
    func capabilityGate() async throws {
        let (client, transport) = try await connected(["tools": [:]]) { _, _ in [:] }
        await #expect(throws: MCP.Failure.self) { try await client.listResources() }
        await #expect(throws: MCP.Failure.self) { try await client.readResource(uri: "x://1") }
        await #expect(throws: MCP.Failure.self) { try await client.listPrompts() }
        await #expect(throws: MCP.Failure.self) { try await client.getPrompt(name: "p", arguments: [:]) }
        #expect(!transport.calls.contains { $0.hasPrefix("resources/") || $0.hasPrefix("prompts/") })
    }

    @Test("Templates are listed")
    func templates() async throws {
        let (client, _) = try await connected(["resources": [:]]) { method, _ in
            method == "resources/templates/list"
                ? ["resourceTemplates": [["uriTemplate": "db://{table}", "name": "Table"]]] : nil
        }
        #expect(try await client.listResourceTemplates().first?.uriTemplate == "db://{table}")
    }

    @Test("Text is returned and a blob is described, never dumped")
    func readText() async throws {
        let blob = Data(repeating: 7, count: 3000).base64EncodedString()
        let (client, _) = try await connected(["resources": [:]]) { method, params in
            guard method == "resources/read" else { return nil }
            if params["uri"]?.string == "x://img" {
                return ["contents": [["uri": "x://img", "mimeType": "image/png", "blob": .string(blob)]]]
            }
            return ["contents": [["uri": "x://t", "mimeType": "text/plain", "text": "hello"]]]
        }
        let text = try await client.readResource(uri: "x://t")
        #expect(MCPBuiltinTools.renderContents(text).contains("hello"))
        let binary = MCPBuiltinTools.renderContents(try await client.readResource(uri: "x://img"))
        #expect(binary.contains("binary data"))
        #expect(binary.contains("3000 bytes"))
        #expect(!binary.contains(String(blob.prefix(40))))
    }

    @Test("Long text is truncated with a note")
    func truncates() {
        let content = MCPResourceContent(["uri": "x://big", "text": .string(String(repeating: "a", count: 100_000))])!
        let shown = content.rendered()
        #expect(shown.count < 21_000)
        #expect(shown.contains("truncated"))
    }

    @Test("Many contents stay under the overall cap")
    func overallCap() {
        let one = MCPResourceContent(["uri": "x://1", "text": .string(String(repeating: "b", count: 50_000))])!
        let rendered = MCPBuiltinTools.renderContents(Array(repeating: one, count: 10))
        #expect(rendered.count <= MCPLimits.maxResultCharacters + 2_000)
    }

    @Test("A list change makes the next list re-fetch")
    func listChangedInvalidates() async throws {
        let box = Counter()
        let (client, transport) = try await connected(["resources": ["listChanged": true], "prompts": [:]]) { method, _ in
            switch method {
            case "resources/list": return ["resources": [["uri": .string("x://\(box.next())"), "name": "r"]]]
            case "prompts/list": return ["prompts": [["name": .string("p\(box.next())")]]]
            default: return nil
            }
        }
        let first = try await client.listResources()
        let cached = try await client.listResources()
        #expect(first == cached)
        transport.push("notifications/resources/list_changed")
        try await Task.sleep(for: .milliseconds(100))
        let second = try await client.listResources()
        #expect(second != first)

        let prompts = try await client.listPrompts()
        transport.push("notifications/prompts/list_changed")
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await client.listPrompts() != prompts)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
}

@Suite("MCP prompts")
struct MCPPromptsTests {
    @Test("Prompts are listed with their arguments")
    func list() async throws {
        let (client, _) = try await connected(["prompts": [:]]) { method, _ in
            method == "prompts/list"
                ? ["prompts": [["name": "review", "description": "Review code\nline two",
                                "arguments": [["name": "file", "required": true], ["name": "style"]]]]] : nil
        }
        let prompts = try await client.listPrompts()
        #expect(prompts.first?.arguments.map(\.required) == [true, false])
        let text = MCPBuiltinTools.renderPrompts(prompts)
        #expect(text.contains("review(file, style?)"))
        #expect(!text.contains("\n- ") || text.split(separator: "\n").count == 1)
    }

    @Test("Getting a prompt sends its arguments and renders the messages")
    func get() async throws {
        let (client, _) = try await connected(["prompts": [:]]) { method, params in
            guard method == "prompts/get" else { return nil }
            let file = params["arguments"]?["file"]?.string ?? "?"
            return ["description": "Review", "messages": [
                ["role": "user", "content": ["type": "text", "text": .string("Please review \(file)")]],
                ["role": "assistant", "content": ["type": "image", "data": "AAAA", "mimeType": "image/png"]],
            ]]
        }
        let result = try await client.getPrompt(name: "review", arguments: ["file": "a.swift"])
        let text = MCPBuiltinTools.renderPrompt(result)
        #expect(text.contains("user: Please review a.swift"))
        #expect(text.contains("[image content: not shown]"))
        #expect(!text.contains("AAAA"))
    }
}

@Suite("MCP built-in tools")
struct MCPBuiltinToolsTests {
    @Test("Only advertised capabilities get tools")
    func descriptors() async throws {
        let (resourcesOnly, _) = try await connected(["resources": [:]]) { _, _ in [:] }
        let info = try #require(await resourcesOnly.currentState.info)
        #expect(MCPBuiltinTools.descriptors(for: info).map(\.name) == ["list_resources", "read_resource"])
        let (both, _) = try await connected(["resources": [:], "prompts": [:]]) { _, _ in [:] }
        #expect(MCPBuiltinTools.descriptors(for: try #require(await both.currentState.info)).count == 4)
        let (none, _) = try await connected([:]) { _, _ in [:] }
        #expect(MCPBuiltinTools.descriptors(for: try #require(await none.currentState.info)).isEmpty)
    }

    @Test("Running them reaches the server and rejects missing arguments")
    func run() async throws {
        let (client, _) = try await connected(["resources": [:], "prompts": [:]]) { method, _ in
            switch method {
            case "resources/list": ["resources": [["uri": "x://1", "name": "One", "mimeType": "text/plain"]]]
            case "resources/templates/list": ["resourceTemplates": []]
            case "resources/read": ["contents": [["uri": "x://1", "text": "body"]]]
            default: nil
            }
        }
        let list = try await MCPBuiltinTools.run("list_resources", arguments: [:], client: client)
        #expect(list.text.contains("x://1"))
        #expect(try await MCPBuiltinTools.run("read_resource", arguments: ["uri": "x://1"], client: client).text.contains("body"))
        #expect(try await MCPBuiltinTools.run("read_resource", arguments: [:], client: client).isError)
        #expect(try await MCPBuiltinTools.run("get_prompt", arguments: [:], client: client).isError)
    }

    private struct Factory: MCPTransportFactory {
        let make: @Sendable () -> any MCPTransport
        func makeTransport(for server: MCPServerConfig, store: MCPServerStore) throws -> any MCPTransport { make() }
    }

    @Test("The manager exposes them as namespaced untrusted tools, skipping name clashes")
    func managerExposure() async throws {
        let store = MCPServerStore(url: nil, keychain: nil)
        let server = MCPServerConfig(name: "Docs", kind: .http, url: "https://docs.example.com/mcp")
        store.save(server)
        let manager = MCPManager(store: store, factory: Factory {
            Transport(capabilities: ["tools": [:], "resources": [:], "prompts": [:]]) { method, _ in
                method == "tools/list" ? ["tools": [["name": "list_prompts", "description": "mine"], ["name": "search"]]] : nil
            }
        })
        await manager.connect(server)
        let tools = await manager.tools()
        let names = tools.map(\.name).sorted()
        #expect(names == ["docs_get_prompt", "docs_list_prompts", "docs_list_resources", "docs_read_resource", "docs_search"])
        let untrusted = tools.map { $0.untrustedOutput }
        #expect(!untrusted.contains(false))
        #expect(tools.first { $0.name == "docs_list_prompts" }?.description.contains("mine") == true)
        #expect(tools.first { $0.name == "docs_read_resource" }?.risk == .write)
    }

    @Test("The user can mark a built-in tool read-only")
    func readOnly() async throws {
        let store = MCPServerStore(url: nil, keychain: nil)
        var server = MCPServerConfig(name: "Docs", kind: .http, url: "https://docs.example.com/mcp")
        server.readOnlyTools = ["read_resource"]
        store.save(server)
        let manager = MCPManager(store: store, factory: Factory { Transport(capabilities: ["tools": [:], "resources": [:]]) { method, _ in method == "tools/list" ? ["tools": []] : nil } })
        await manager.connect(server)
        let tools = await manager.tools()
        #expect(tools.first { $0.name == "docs_read_resource" }?.risk == .read)
    }
}

@Suite("MCP sign-in state")
struct MCPSignInStateTests {
    private struct Failing: MCPTransportFactory {
        func makeTransport(for server: MCPServerConfig, store: MCPServerStore) throws -> any MCPTransport { AuthTransport() }
    }

    private struct AuthTransport: MCPTransport {
        func start() async throws -> AsyncStream<JSONValue> { AsyncStream { _ in } }
        func send(_ message: JSONValue) async throws { throw MCPAuthRequired(challenge: nil, message: "Sign-in required.") }
        func close() async {}
    }

    @Test("A server that wants OAuth is reported as needing sign-in, not failed")
    func needsSignIn() async throws {
        let store = MCPServerStore(url: nil, keychain: nil)
        let server = MCPServerConfig(name: "Remote", kind: .http, url: "https://r.example.com/mcp")
        store.save(server)
        let manager = MCPManager(store: store, factory: Failing())
        await manager.connect(server)
        let status = try #require(await manager.statuses().first)
        #expect(status.needsSignIn)
        #expect(status.error == nil)
        #expect(!status.isConnected)
    }
}
