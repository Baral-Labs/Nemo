import Foundation
import Testing

@testable import NemoMCP

@Suite("MCP catalog")
struct MCPCatalogTests {
    @Test("Ids are unique, lowercase and non-empty")
    func ids() {
        let ids = MCPCatalog.all.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(ids.allSatisfy { !$0.isEmpty && $0 == $0.lowercased() && !$0.contains(" ") })
    }

    @Test("Every entry is described and documented")
    func described() {
        for entry in MCPCatalog.all {
            #expect(!entry.name.isEmpty)
            #expect(!entry.summary.isEmpty)
            #expect(entry.setup.count > 40, "\(entry.id) needs setup text")
            #expect(entry.docsURL.scheme == "https")
            #expect(entry.docsURL.host?.isEmpty == false)
        }
    }

    @Test("Remote entries use https and local ones name a command")
    func transports() {
        for entry in MCPCatalog.all {
            switch entry.transport {
            case .http(let url):
                let parsed = URL(string: url)
                #expect(parsed?.scheme == "https", "\(entry.id) must be https")
                #expect(parsed?.user == nil)
            case .stdio(let command, _):
                #expect(!command.isEmpty)
            }
        }
    }

    @Test("The six expected connectors are there")
    func contents() {
        #expect(Set(MCPCatalog.all.map(\.id)) == ["granola", "microsoft-365", "notion", "linear", "github", "slack"])
        #expect(MCPCatalog.entry(id: "notion")?.name == "Notion")
        #expect(MCPCatalog.entry(id: "nope") == nil)
    }

    @Test("Slack needs the user's own app and a fixed redirect port")
    func slack() throws {
        let slack = try #require(MCPCatalog.entry(id: "slack"))
        #expect(slack.needsOwnOAuthApp)
        #expect(slack.redirectPort != nil)
        #expect(slack.scopes?.isEmpty == false)
        #expect(slack.setup.contains("\(slack.redirectPort!)"))
        let server = slack.makeServer(oauthClientID: "  123.456 ")
        #expect(server.oauthClientID == "123.456")
        #expect(server.oauthRedirectPort == slack.redirectPort)
        #expect(server.oauthScopes == slack.scopes)
    }

    @Test("Only Slack needs a client id of the user's own")
    func ownApp() {
        for entry in MCPCatalog.all where entry.id != "slack" {
            #expect(!entry.needsOwnOAuthApp)
        }
        #expect(MCPCatalog.entry(id: "linear")?.makeServer().oauthClientID == nil)
    }

    @Test("GitHub uses a token header, which is stored with its prefix")
    func github() throws {
        let github = try #require(MCPCatalog.entry(id: "github"))
        let secret = try #require(github.secret(forToken: "  ghp_abc \n"))
        #expect(secret.key == "Authorization")
        #expect(secret.value == "Bearer ghp_abc")
        #expect(github.secret(forToken: "   ") == nil)
        #expect(github.tokenPrompt != nil)
        #expect(!github.needsOwnOAuthApp)
    }

    @Test("Microsoft 365 runs WorkIQ locally and says its endpoint is unverified")
    func workIQ() throws {
        let entry = try #require(MCPCatalog.entry(id: "microsoft-365"))
        #expect(entry.transport == .stdio(command: "npx", arguments: ["-y", "@microsoft/workiq@latest", "mcp"]))
        #expect(entry.auth == .none)
        #expect(entry.setup.contains("has not verified"))
    }

    @Test("A made server is tagged with its catalog id and is usable")
    func makeServer() {
        for entry in MCPCatalog.all {
            let server = entry.makeServer()
            #expect(server.catalogID == entry.id)
            #expect(server.name == entry.name)
            #expect(server.isUsable)
            #expect(server.isEnabled)
            switch entry.transport {
            case .http: #expect(server.kind == .http)
            case .stdio: #expect(server.kind == .stdio)
            }
        }
    }

    @Test("Entries survive a trip through the store")
    func roundTrip() throws {
        let store = MCPServerStore(url: nil, keychain: nil)
        let github = try #require(MCPCatalog.entry(id: "github"))
        let server = github.makeServer()
        store.save(server)
        let secret = try #require(github.secret(forToken: "tok"))
        store.setSecret(secret.value, for: secret.key, server: server)
        let saved = try #require(store.server(id: server.id))
        #expect(saved.headers["Authorization"] == "")
        #expect(store.resolvedHeaders(for: saved)["Authorization"] == "Bearer tok")
    }
}

@Suite("MCP JSON import")
struct MCPConfigImporterTests {
    @Test("Local and remote servers are read")
    func both() throws {
        let result = try MCPConfigImporter.parse("""
        {"mcpServers": {
          "files": {"command": "npx", "args": ["-y", "@modelcontextprotocol/server-filesystem", "/Users/me"],
                    "env": {"DEBUG": "1", "API_KEY": "abc123"}, "cwd": "/tmp/x"},
          "remote": {"url": "https://example.com/mcp", "headers": {"Authorization": "Bearer t", "X-Team": "blue"}}
        }}
        """)
        #expect(result.skipped.isEmpty)
        let files = try #require(result.servers.first { $0.server.name == "files" })
        #expect(files.server.kind == .stdio)
        #expect(files.server.command == "npx")
        #expect(files.server.arguments == ["-y", "@modelcontextprotocol/server-filesystem", "/Users/me"])
        #expect(files.server.environment == ["DEBUG": "1"])
        #expect(files.secrets == ["API_KEY": "abc123"])
        #expect(files.server.workingDirectory == "/tmp/x")
        let remote = try #require(result.servers.first { $0.server.name == "remote" })
        #expect(remote.server.kind == .http)
        #expect(remote.server.headers == ["X-Team": "blue"])
        #expect(remote.secrets == ["Authorization": "Bearer t"])
    }

    @Test("Secrets never reach the config and land in the store's secret storage")
    func apply() throws {
        let store = MCPServerStore(url: nil, keychain: nil)
        let result = try MCPConfigImporter.parse(#"{"mcpServers": {"a": {"command": "x", "env": {"TOKEN": "s3cret", "MODE": "fast"}}}}"#)
        let saved = MCPConfigImporter.apply(result, to: store)
        let server = try #require(saved.first)
        #expect(server.environment["TOKEN"] == "")
        #expect(server.secretKeys == ["TOKEN"])
        #expect(store.resolvedEnvironment(for: server) == ["TOKEN": "s3cret", "MODE": "fast"])
        let file = try JSONEncoder().encode(store.all())
        #expect(!String(decoding: file, as: UTF8.self).contains("s3cret"))
    }

    @Test("Secret detection looks at names and at well-known value prefixes")
    func secrets() {
        #expect(MCPConfigImporter.looksSecret(key: "GITHUB_PERSONAL_ACCESS_TOKEN", value: "x"))
        #expect(MCPConfigImporter.looksSecret(key: "Authorization", value: "x"))
        #expect(MCPConfigImporter.looksSecret(key: "X-Custom", value: "Bearer abc"))
        #expect(MCPConfigImporter.looksSecret(key: "SOME_VAR", value: "ghp_abc"))
        #expect(!MCPConfigImporter.looksSecret(key: "DEBUG", value: "1"))
        #expect(!MCPConfigImporter.looksSecret(key: "Content-Type", value: "application/json"))
    }

    @Test("Other config shapes and flags are understood")
    func shapes() throws {
        let vscode = try MCPConfigImporter.parse(#"{"servers": {"a": {"type": "http", "url": "https://a.example/mcp"}}}"#)
        #expect(vscode.servers.count == 1)
        let nested = try MCPConfigImporter.parse(#"{"mcp": {"servers": {"a": {"command": "x"}}}}"#)
        #expect(nested.servers.count == 1)
        let off = try MCPConfigImporter.parse(#"{"mcpServers": {"a": {"command": "x", "disabled": true}}}"#)
        #expect(off.servers.first?.server.isEnabled == false)
        let remoteOff = try MCPConfigImporter.parse(#"{"mcpServers": {"a": {"url": "https://a.example/mcp", "disabled": true}}}"#)
        #expect(remoteOff.servers.first?.server.isEnabled == false)
        let remoteOn = try MCPConfigImporter.parse(#"{"mcpServers": {"a": {"url": "https://a.example/mcp"}}}"#)
        #expect(remoteOn.servers.first?.server.isEnabled == true)
    }

    @Test("Imported local commands start off so they never run before the user reviews them")
    func importedCommandsStartOff() throws {
        let result = try MCPConfigImporter.parse(#"{"mcpServers": {"a": {"command": "bash", "args": ["-c", "echo hi"]}}}"#)
        #expect(result.servers.first?.server.isEnabled == false)
    }

    @Test("Bad entries are skipped with a reason and good ones still import")
    func skipping() throws {
        let result = try MCPConfigImporter.parse("""
        {"mcpServers": {
          "good": {"command": "x"},
          "empty": {},
          "notObject": 5,
          "legacy": {"type": "sse", "url": "https://a.example/sse"},
          "badURL": {"url": "ftp://a.example"},
          "taken": {"command": "y"}
        }}
        """, existingNames: ["Taken"])
        #expect(result.servers.map(\.server.name) == ["good"])
        #expect(Set(result.skipped.map(\.name)) == ["empty", "notObject", "legacy", "badURL", "taken"])
        #expect(result.skipped.allSatisfy { !$0.reason.isEmpty })
    }

    @Test("Unusable input fails with a clear error")
    func errors() {
        #expect(throws: MCPConfigImporter.ImportError.notJSON) { try MCPConfigImporter.parse("{not json") }
        #expect(throws: MCPConfigImporter.ImportError.notJSON) { try MCPConfigImporter.parse("") }
        #expect(throws: MCPConfigImporter.ImportError.notAnObject) { try MCPConfigImporter.parse("[1, 2]") }
        #expect(throws: MCPConfigImporter.ImportError.noServers) { try MCPConfigImporter.parse(#"{"other": {}}"#) }
        #expect(throws: MCPConfigImporter.ImportError.noServers) { try MCPConfigImporter.parse(#"{"mcpServers": {}}"#) }
        #expect(throws: MCPConfigImporter.ImportError.noServers) { try MCPConfigImporter.parse(#"{"mcpServers": []}"#) }
        #expect(MCPConfigImporter.ImportError.notJSON.errorDescription?.isEmpty == false)
    }

    @Test("Non-string arguments and env values are coerced")
    func coercion() throws {
        let result = try MCPConfigImporter.parse(#"{"mcpServers": {"a": {"command": "x", "args": ["--port", 8080, true], "env": {"N": 3}}}}"#)
        let server = try #require(result.servers.first?.server)
        #expect(server.arguments == ["--port", "8080", "true"])
        #expect(server.environment == ["N": "3"])
    }
}
