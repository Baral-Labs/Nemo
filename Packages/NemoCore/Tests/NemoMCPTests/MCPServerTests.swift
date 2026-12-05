import Foundation
import NemoAgent
import NemoAI
import Testing

@testable import NemoMCP

@Suite("MCP server configuration")
struct MCPServerConfigTests {
    @Test("The tool prefix is a readable slug of the name")
    func toolPrefix() {
        #expect(MCPServerConfig(name: "GitHub Issues").toolPrefix == "github_issues")
        #expect(MCPServerConfig(name: "  Things 3! ").toolPrefix == "things_3")
    }

    @Test("A name with nothing usable in it still yields a prefix")
    func toolPrefixFallback() {
        let prefix = MCPServerConfig(name: "***").toolPrefix
        #expect(prefix.hasPrefix("mcp_"))
    }

    @Test("A server is only usable once it has somewhere to connect to")
    func usable() {
        #expect(!MCPServerConfig(name: "A", kind: .stdio).isUsable)
        #expect(MCPServerConfig(name: "A", kind: .stdio, command: "/usr/bin/env").isUsable)
        #expect(!MCPServerConfig(name: "A", kind: .http, url: "not a url").isUsable)
        #expect(MCPServerConfig(name: "A", kind: .http, url: "https://example.com/mcp").isUsable)
    }

    @Test("Secret accounts are scoped per server, so two servers can share a key name")
    func secretAccounts() {
        let first = MCPServerConfig(name: "A")
        let second = MCPServerConfig(name: "B")
        #expect(first.secretAccount(for: "TOKEN") != second.secretAccount(for: "TOKEN"))
    }
}

@Suite("MCP server store")
struct MCPServerStoreTests {
    @Test("Saving the same id replaces rather than duplicates")
    func saveReplaces() {
        let store = MCPServerStore(url: nil, keychain: nil)
        var server = MCPServerConfig(name: "One")
        store.save(server)
        server.name = "Renamed"
        store.save(server)
        #expect(store.all().count == 1)
        #expect(store.server(id: server.id)?.name == "Renamed")
    }

    @Test("Deleting removes only that server")
    func delete() {
        let store = MCPServerStore(url: nil, keychain: nil)
        let keep = MCPServerConfig(name: "Keep")
        let drop = MCPServerConfig(name: "Drop")
        store.save(keep)
        store.save(drop)
        store.delete(id: drop.id)
        #expect(store.all().map(\.name) == ["Keep"])
    }

    @Test("Configurations survive a round trip through the file")
    func persistence() throws {
        let url = URL.temporaryDirectory.appending(path: "mcp-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        let store = MCPServerStore(url: url, keychain: nil)
        let server = MCPServerConfig(name: "Files", command: "/usr/bin/true", arguments: ["--stdio"],
                                     environment: ["ROOT": "/tmp"], readOnlyTools: ["list"])
        store.save(server)

        let reloaded = MCPServerStore(url: url, keychain: nil)
        let loaded = try #require(reloaded.server(id: server.id))
        #expect(loaded.name == "Files")
        #expect(loaded.arguments == ["--stdio"])
        #expect(loaded.environment["ROOT"] == "/tmp")
        #expect(loaded.readOnlyTools == ["list"])
    }

    @Test("Without a keychain, empty values are dropped from the environment")
    func resolvedEnvironmentSkipsBlanks() {
        let store = MCPServerStore(url: nil, keychain: nil)
        let server = MCPServerConfig(name: "A", environment: ["SET": "1", "BLANK": ""])
        store.save(server)
        #expect(store.resolvedEnvironment(for: server) == ["SET": "1"])
    }
}

@Suite("MCP tools as agent tools")
struct MCPAgentToolTests {
    private func descriptor(_ value: JSONValue) -> MCPToolDescriptor {
        MCPToolDescriptor(value)!
    }

    private func tool(_ value: JSONValue, server: MCPServerConfig) -> MCPAgentTool {
        MCPAgentTool(descriptor: descriptor(value), server: server) { _, _ in
            MCPToolResult(["content": [["type": "text", "text": "ok"]]])
        }
    }

    @Test("Tool names are namespaced per server and stay snake_case")
    func names() {
        #expect(MCPAgentTool.toolName("create-issue", prefix: "github") == "github_create_issue")
        #expect(MCPAgentTool.toolName("Search Files", prefix: "fs") == "fs_search_files")
        #expect(MCPAgentTool.toolName("notion-query-meeting-notes", prefix: "notion") == "notion_query_meeting_notes")
    }

    @Test("Long names are capped so providers don't reject them")
    func nameLength() {
        let name = MCPAgentTool.toolName(String(repeating: "a", count: 200), prefix: "server")
        #expect(name.count == 64)
    }

    @Test("Two servers offering the same tool get different names")
    func nameCollision() {
        let first = tool(["name": "search"], server: MCPServerConfig(name: "Notes"))
        let second = tool(["name": "search"], server: MCPServerConfig(name: "Mail"))
        #expect(first.name != second.name)
    }

    @Test("A destructive hint is honoured")
    func destructiveRisk() {
        let tool = tool(["name": "delete", "annotations": ["destructiveHint": true]],
                        server: MCPServerConfig(name: "Files"))
        #expect(tool.risk == .destructive)
    }

    @Test("A server claiming read-only is still treated as write")
    func readOnlyHintIsNotTrusted() {
        let tool = tool(["name": "list", "annotations": ["readOnlyHint": true]],
                        server: MCPServerConfig(name: "Files"))
        #expect(tool.risk == .write)
    }

    @Test("Only the user marking a tool read-only lowers its tier")
    func userMarkedReadOnly() {
        let server = MCPServerConfig(name: "Files", readOnlyTools: ["list"])
        #expect(tool(["name": "list"], server: server).risk == .read)
        #expect(tool(["name": "write"], server: server).risk == .write)
    }

    @Test("The description says the tool is only for its own service")
    func descriptionScopesTheConnector() {
        let tool = tool(["name": "list_pages", "description": "Lists pages."],
                        server: MCPServerConfig(name: "Notion"))
        #expect(tool.description.hasPrefix("Lists pages."))
        #expect(tool.description.contains("“Notion” connector"))
        #expect(tool.description.contains("only when the request is about Notion itself"))
        #expect(tool.description.contains("never as a substitute for this Mac's own apps"))
    }

    @Test("Results from a server are always treated as untrusted")
    func untrusted() {
        #expect(tool(["name": "list"], server: MCPServerConfig(name: "A")).untrustedOutput)
    }

    @Test("The description says which connector a tool came from")
    func description() {
        let tool = tool(["name": "list", "description": "Lists files"], server: MCPServerConfig(name: "Files"))
        #expect(tool.description.contains("Lists files"))
        #expect(tool.description.contains("Files"))
    }

    @Test("Running a tool returns its text")
    func run() async throws {
        let tool = tool(["name": "list"], server: MCPServerConfig(name: "A"))
        #expect(try await tool.run(.object([:])) == "ok")
    }

    @Test("A tool reporting an error throws instead of returning the text as success")
    func runError() async {
        let server = MCPServerConfig(name: "A")
        let tool = MCPAgentTool(descriptor: descriptor(["name": "boom"]), server: server) { _, _ in
            MCPToolResult(["isError": true, "content": [["type": "text", "text": "Nope"]]])
        }
        await #expect(throws: (any Error).self) { try await tool.run(.object([:])) }
    }
}
