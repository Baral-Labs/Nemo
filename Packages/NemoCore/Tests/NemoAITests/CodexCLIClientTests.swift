#if os(macOS)
import Foundation
import Testing
@testable import NemoAI

@Suite("OpenAI subscription CLI")
struct CodexCLIClientTests {
    @Test func loginCommandQuotesThePath() {
        let command = CodexCLI.loginCommand(executable: URL(filePath: "/Users/o'brien/bin/codex"))
        #expect(command == "'/Users/o'\\''brien/bin/codex' login")
    }

    @Test func environmentDropsAPIKeysAndInjectsBridgeToken() {
        let base = ["PATH": "/usr/bin", "OPENAI_API_KEY": "sk-1", "CODEX_API_KEY": "sk-2", "HOME": "/Users/me",
                    "NEMO_TOOL_BRIDGE_TOKEN": "stale"]
        let withToken = CodexCLI.environment(for: URL(filePath: "/opt/tools/codex"), bridgeToken: "secret", base: base)
        #expect(withToken["OPENAI_API_KEY"] == nil)
        #expect(withToken["CODEX_API_KEY"] == nil)
        #expect(withToken["HOME"] == "/Users/me")
        #expect(withToken["NEMO_TOOL_BRIDGE_TOKEN"] == "secret")
        let path = withToken["PATH"] ?? ""
        #expect(path.hasPrefix("/opt/tools:/usr/bin:"))
        #expect(!path.contains("/opt/tools/:"))
        #expect(path.contains("/opt/homebrew/bin"))

        let withoutToken = CodexCLI.environment(for: URL(filePath: "/opt/tools/codex"), base: base)
        #expect(withoutToken["NEMO_TOOL_BRIDGE_TOKEN"] == nil)
        #expect(withoutToken["OPENAI_API_KEY"] == nil)
    }

    @Test func buildsArguments() {
        let base = ["exec", "-", "--json", "--ephemeral", "--skip-git-repo-check", "--ignore-user-config",
                    "--ignore-rules", "--sandbox", "read-only"]
        #expect(CodexCLIClient.arguments(model: "", mcpServerURL: nil) == base)
        #expect(CodexCLIClient.arguments(model: "gpt-5.4", mcpServerURL: nil) == base + ["-m", "gpt-5.4"])

        let url = URL(string: "http://127.0.0.1:4321/mcp")!
        let bridged = CodexCLIClient.arguments(model: "gpt-5.3-codex", mcpServerURL: url)
        #expect(bridged == base + ["-m", "gpt-5.3-codex",
                                   "-c", "mcp_servers.nemo.url=\"http://127.0.0.1:4321/mcp\"",
                                   "-c", "mcp_servers.nemo.bearer_token_env_var=\"NEMO_TOOL_BRIDGE_TOKEN\"",
                                   "-c", "mcp_servers.nemo.default_tools_approval_mode=\"approve\""])
        #expect(!bridged.contains { $0.localizedCaseInsensitiveContains("bearer ") })
        #expect(!bridged.contains { $0.contains("Authorization") })
    }

    @Test func listsCuratedModels() async throws {
        let models = try await CodexCLIClient(executable: URL(filePath: "/usr/bin/false")).listModels()
        #expect(models.map(\.id) == ["gpt-5.3-codex", "gpt-5.4", "gpt-5.1-codex-mini"])
    }

    @Test func agentMessageUpdatesEmitOnlyNewText() {
        var parser = CodexCLIClient.StreamParser()
        #expect(parser.parse(#"{"type":"item.updated","item":{"id":"m1","type":"agent_message","text":"Hel"}}"#)
                == .event(.text("Hel")))
        #expect(parser.parse(#"{"type":"item.updated","item":{"id":"m1","type":"agent_message","text":"Hello, wo"}}"#)
                == .event(.text("lo, wo")))
        #expect(parser.parse(#"{"type":"item.completed","item":{"id":"m1","type":"agent_message","text":"Hello, world"}}"#)
                == .event(.text("rld")))
        #expect(parser.parse(#"{"type":"item.completed","item":{"id":"m1","type":"agent_message","text":"Hello, world"}}"#)
                == .ignore)
    }

    @Test func reasoningUpdatesEmitOnlyNewText() {
        var parser = CodexCLIClient.StreamParser()
        #expect(parser.parse(#"{"type":"item.updated","item":{"id":"r1","type":"reasoning","text":"Thinking"}}"#)
                == .event(.reasoning("Thinking")))
        #expect(parser.parse(#"{"type":"item.completed","item":{"id":"r1","type":"reasoning","text":"Thinking hard"}}"#)
                == .event(.reasoning(" hard")))
    }

    @Test func separateItemsEmitIndependently() {
        var parser = CodexCLIClient.StreamParser()
        #expect(parser.parse(#"{"type":"item.completed","item":{"id":"a","type":"agent_message","text":"One"}}"#)
                == .event(.text("One")))
        #expect(parser.parse(#"{"type":"item.completed","item":{"id":"b","type":"agent_message","text":"Two"}}"#)
                == .event(.text("Two")))
        #expect(parser.parse(#"{"type":"item.completed","item":{"id":"c","type":"agent_message","content":[{"type":"output_text","text":"Th"},{"type":"output_text","text":"ree"}]}}"#)
                == .event(.text("Three")))
    }

    @Test func parsesTurnOutcomes() {
        var parser = CodexCLIClient.StreamParser()
        #expect(parser.parse(#"{"type":"turn.completed","usage":{"input_tokens":120,"cached_input_tokens":0,"output_tokens":45}}"#)
                == .completed(AIUsage(inputTokens: 120, outputTokens: 45)))
        #expect(parser.parse(#"{"type":"turn.completed"}"#) == .completed(nil))
        #expect(parser.parse(#"{"type":"turn.failed","error":{"message":"You've hit your usage limit."}}"#)
                == .error("You've hit your usage limit."))
        #expect(parser.parse(#"{"type":"error","message":"stream disconnected"}"#) == .error("stream disconnected"))
    }

    @Test func ignoresOtherLines() {
        var parser = CodexCLIClient.StreamParser()
        #expect(parser.parse(#"{"type":"thread.started","thread_id":"t1"}"#) == .ignore)
        #expect(parser.parse(#"{"type":"turn.started"}"#) == .ignore)
        #expect(parser.parse(#"{"type":"item.completed","item":{"id":"x","type":"command_execution","command":"ls","text":"out"}}"#)
                == .ignore)
        #expect(parser.parse("Reading prompt from stdin...") == .ignore)
        #expect(parser.parse("") == .ignore)
    }

    @Test func mapsErrors() {
        #expect(CodexCLIClient.mapError("401 Unauthorized: please run codex login")
                == .notSignedIn("Sign in to OpenAI from Settings › AI (runs `codex login`)."))
        #expect(CodexCLIClient.mapError("You've hit your usage limit")
                == .rateLimited("OpenAI usage limit reached: You've hit your usage limit"))
        #expect(CodexCLIClient.mapError("503 Service Unavailable")
                == .unavailable("OpenAI Codex is unavailable right now: 503 Service Unavailable"))
        #expect(CodexCLIClient.mapError("model is not supported") == .provider("model is not supported"))
    }

    @Test func factoryReportsMissingCLI() {
        let config = AIProviderConfig(kind: .openAISubscription, executablePath: "/nonexistent/path/codex")
        do {
            _ = try AIClientFactory.make(config: config, apiKey: nil)
            Issue.record("Expected the factory to throw")
        } catch let error as AIError {
            #expect(error == .unavailable("Install the OpenAI Codex CLI (npm i -g @openai/codex), then sign in from Settings › AI."))
        } catch {
            Issue.record("Unexpected error \(error)")
        }
    }
}
#endif
