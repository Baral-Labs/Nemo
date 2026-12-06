import Foundation
import Testing
@testable import NemoAI

@Suite("Subscription provider kinds")
struct SubscriptionProviderKindTests {
    @Test func claudeAndOpenAISubscriptionsUseTheirCLIs() {
        #expect(AIProviderKind.claudeSubscription.displayName == "Claude (Subscription)")
        #expect(AIProviderKind.openAISubscription.displayName == "OpenAI (Subscription)")
        #expect(AIProviderKind.claudeSubscription.wireProtocol == .claudeCLI)
        #expect(AIProviderKind.openAISubscription.wireProtocol == .codexCLI)
        #expect(AIProviderKind.claudeSubscription.suggestedModels == ["sonnet", "opus", "haiku"])
        #expect(AIProviderKind.openAISubscription.suggestedModels == ["gpt-5.3-codex", "gpt-5.4", "gpt-5.1-codex-mini"])
        for kind in [AIProviderKind.claudeSubscription, .openAISubscription] {
            #expect(kind.usesCLI)
            #expect(!kind.usesAPIKey)
            #expect(!kind.requiresAPIKey)
            #expect(!kind.hasEditableBaseURL)
            #expect(kind.defaultBaseURL.isEmpty)
            #expect(kind.supportsTools)
            #expect(kind.runsScheduledTasks)
            #expect(kind.symbolName == "terminal")
            #expect(!AIProviderConfig(kind: kind).runsOnThisMac)
        }
        #expect(AIProviderKind.githubCopilot.usesCLI)
        #expect(!AIProviderKind.anthropic.usesCLI)
        #expect(!AIProviderKind.appleOnDevice.usesAPIKey)
        #expect(AIProviderKind.anthropic.usesAPIKey)
    }
}

#if os(macOS)
@Suite("Claude subscription CLI")
struct ClaudeCLIClientTests {
    @Test func loginCommandQuotesThePath() {
        let command = ClaudeCLI.loginCommand(executable: URL(filePath: "/Users/o'brien/bin/claude"))
        #expect(command == "'/Users/o'\\''brien/bin/claude' auth login")
    }

    @Test func environmentDropsAPIKeysAndExtendsPath() {
        let environment = ClaudeCLI.environment(for: URL(filePath: "/opt/tools/claude"),
                                                base: ["PATH": "/usr/bin", "ANTHROPIC_API_KEY": "sk-ant", "HOME": "/Users/me"])
        #expect(environment["ANTHROPIC_API_KEY"] == nil)
        #expect(environment["HOME"] == "/Users/me")
        #expect(environment["ENABLE_TOOL_SEARCH"] == "false")
        let path = environment["PATH"] ?? ""
        #expect(path.hasPrefix("/opt/tools:/usr/bin:"))
        #expect(path.contains("/opt/homebrew/bin"))
    }

    @Test func parsesAuthStatus() {
        let signedIn = #"{"loggedIn": true, "authMethod": "claude.ai", "email": "me@example.com", "subscriptionType": "max"}"#
        #expect(ClaudeCLI.parseAuthStatus(Data(signedIn.utf8)) == ClaudeCLI.AuthStatus(
            loggedIn: true, email: "me@example.com", authMethod: "claude.ai", subscriptionType: "max"))
        let signedOut = "warning: something\n{\"loggedIn\": false, \"authMethod\": \"none\"}\n"
        #expect(ClaudeCLI.parseAuthStatus(Data(signedOut.utf8)) == ClaudeCLI.AuthStatus(loggedIn: false, authMethod: "none"))
        #expect(ClaudeCLI.parseAuthStatus(Data("not json".utf8)) == nil)
    }

    @Test func buildsArguments() {
        let plain = ClaudeCLIClient.arguments(model: "sonnet", systemPrompt: nil, mcpConfigPath: nil)
        #expect(plain == ["-p", "--disable-slash-commands", "--setting-sources", "", "--no-session-persistence", "--tools", "", "--strict-mcp-config",
                          "--output-format", "stream-json", "--verbose", "--include-partial-messages", "--model", "sonnet"])
        let full = ClaudeCLIClient.arguments(model: "opus", systemPrompt: "Be brief.", mcpConfigPath: "/tmp/mcp.json")
        #expect(Array(full.suffix(10)) == ["--model", "opus", "--system-prompt", "Be brief.", "--mcp-config", "/tmp/mcp.json",
                                           "--allowedTools", "mcp__nemo__*", "--permission-mode", "dontAsk"])
        #expect(!full.contains { $0.contains("Bearer") })
    }

    @Test func mcpConfigCarriesTheTokenAsAHeader() {
        let json = ClaudeCLIClient.mcpConfigJSON(url: URL(string: "http://127.0.0.1:4242/mcp")!, token: "secret")
        let server = JSONValue.parse(json)?["mcpServers"]?["nemo"]
        #expect(server?["type"]?.string == "http")
        #expect(server?["url"]?.string == "http://127.0.0.1:4242/mcp")
        #expect(server?["headers"]?["Authorization"]?.string == "Bearer secret")
    }

    @Test func parsesStreamLines() {
        let thinking = #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Hmm"}}}"#
        #expect(ClaudeCLIClient.parseStreamLine(thinking) == .event(.reasoning("Hmm")))
        let text = #"{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Hi"}}}"#
        #expect(ClaudeCLIClient.parseStreamLine(text) == .event(.text("Hi")))
        let success = #"{"type":"result","subtype":"success","is_error":false,"result":"Hi there","stop_reason":"end_turn","usage":{"input_tokens":12,"output_tokens":3}}"#
        #expect(ClaudeCLIClient.parseStreamLine(success) == .finalResult(
            "Hi there", usage: AIUsage(inputTokens: 12, outputTokens: 3), stopReason: "end_turn"))
        let failure = #"{"type":"result","subtype":"success","is_error":true,"result":"Not logged in · Please run /login"}"#
        #expect(ClaudeCLIClient.parseStreamLine(failure) == .error("Not logged in · Please run /login"))
        #expect(ClaudeCLIClient.parseStreamLine(#"{"type":"system","subtype":"init"}"#) == .ignore)
        #expect(ClaudeCLIClient.parseStreamLine("garbage") == .ignore)
    }

    @Test func mapsErrors() {
        #expect(ClaudeCLIClient.mapError("Not logged in · Please run /login")
            == .notSignedIn("Sign in to Claude from Settings › AI (runs `claude auth login`)."))
        guard case .rateLimited = ClaudeCLIClient.mapError("Claude AI usage limit reached|1760000000") else {
            Issue.record("expected rateLimited"); return
        }
        guard case .unavailable = ClaudeCLIClient.mapError("API Error: 529 Overloaded") else {
            Issue.record("expected unavailable"); return
        }
        #expect(ClaudeCLIClient.mapError("Something odd happened") == .provider("Something odd happened"))
    }

    @Test func factoryReportsAMissingCLI() {
        let config = AIProviderConfig(kind: .claudeSubscription, executablePath: "/nonexistent/claude")
        do {
            _ = try AIClientFactory.make(config: config, apiKey: nil)
            Issue.record("expected an error")
        } catch let error as AIError {
            guard case .unavailable = error else { Issue.record("unexpected \(error)"); return }
        } catch {
            Issue.record("unexpected \(error)")
        }
    }
}
#endif
