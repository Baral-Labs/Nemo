#if os(macOS)
import Foundation
import NemoCore

/// Locates the OpenAI Codex CLI (`codex`), which Nemo drives in `exec` mode to use the user's ChatGPT subscription.
/// Sign-in is handled entirely by the CLI (`codex login`); Nemo never sees the OAuth token.
public enum CodexCLI {
    public static let installURL = URL(string: "https://developers.openai.com/codex/cli")!

    /// The MCP bridge token travels only through this variable, never on argv.
    static let bridgeTokenEnvVar = "NEMO_TOOL_BRIDGE_TOKEN"

    static var candidatePaths: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        return ["/opt/homebrew/bin/codex", "/usr/local/bin/codex", "\(home)/.local/bin/codex",
                "\(home)/.npm-global/bin/codex", "\(home)/.volta/bin/codex"]
    }

    public static func locate(override: String? = nil) -> URL? {
        if let override = override?.trimmingCharacters(in: .whitespaces), !override.isEmpty {
            let path = (override as NSString).expandingTildeInPath
            return FileManager.default.isExecutableFile(atPath: path) ? URL(filePath: path) : nil
        }
        return candidatePaths.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(filePath: $0) }
    }

    /// Shell command that signs in interactively.
    public static func loginCommand(executable: URL) -> String {
        "'\(executable.path(percentEncoded: false).replacingOccurrences(of: "'", with: "'\\''"))' login"
    }

    /// PATH gains the CLI's folder and the usual bin folders (Node lives there). API-key variables are
    /// removed so Codex uses the ChatGPT sign-in rather than billing a key from the shell.
    static func environment(for executable: URL, bridgeToken: String? = nil,
                            base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = base
        let extraPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        var folder = (executable.path(percentEncoded: false) as NSString).deletingLastPathComponent
        while folder.count > 1, folder.hasSuffix("/") { folder.removeLast() }
        environment["PATH"] = [folder, base["PATH"], extraPath]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ":")
        environment.removeValue(forKey: "OPENAI_API_KEY")
        environment.removeValue(forKey: "CODEX_API_KEY")
        if let bridgeToken {
            environment[bridgeTokenEnvVar] = bridgeToken
        } else {
            environment.removeValue(forKey: bridgeTokenEnvVar)
        }
        return environment
    }

    /// An empty working folder, so Codex doesn't pick up a project's AGENTS.md or repository.
    static var isolatedWorkdir: URL {
        URL.applicationSupportDirectory.appending(path: AppIdentity.name).appending(path: "Codex")
    }

    @discardableResult
    static func prepareWorkdir(_ directory: URL = isolatedWorkdir) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }
}

/// GPT via the user's ChatGPT subscription, through `codex exec --json` in a read-only sandbox.
/// Nemo's tools are offered over ``CopilotToolBridge``'s MCP endpoint.
public struct CodexCLIClient: AIClient {
    public let executable: URL

    public init(executable: URL) {
        self.executable = executable
    }

    static let models: [AIModelInfo] = [
        AIModelInfo(id: "gpt-5.3-codex", displayName: "GPT-5.3 Codex"),
        AIModelInfo(id: "gpt-5.4", displayName: "GPT-5.4"),
        AIModelInfo(id: "gpt-5.1-codex-mini", displayName: "GPT-5.1 Codex Mini"),
    ]

    public func listModels() async throws -> [AIModelInfo] { Self.models }

    static func arguments(model: String, mcpServerURL: URL?) -> [String] {
        var arguments = ["exec", "-", "--json", "--ephemeral", "--skip-git-repo-check", "--ignore-user-config",
                         "--ignore-rules", "--sandbox", "read-only"]
        if !model.isEmpty { arguments += ["-m", model] }
        if let mcpServerURL {
            let server = "mcp_servers.\(CopilotToolBridge.serverName)"
            arguments += [
                "-c", "\(server).url=\"\(mcpServerURL.absoluteString)\"",
                "-c", "\(server).bearer_token_env_var=\"\(CodexCLI.bridgeTokenEnvVar)\"",
                "-c", "\(server).default_tools_approval_mode=\"approve\"",
            ]
        }
        return arguments
    }

    enum StreamAction: Equatable {
        case event(AIStreamEvent)
        case completed(AIUsage?)
        case error(String)
        case ignore
    }

    /// Interprets `codex exec --json` NDJSON. Items repeat their full text as they grow, so the parser
    /// remembers how much of each item it has emitted and only yields the new part.
    struct StreamParser {
        private(set) var emittedText: [String: Int] = [:]
        private(set) var emittedReasoning: [String: Int] = [:]

        mutating func parse(_ line: String) -> StreamAction {
            guard let json = JSONValue.parse(line), json.object != nil else { return .ignore }
            switch json["type"]?.string {
            case "item.started", "item.updated", "item.completed":
                guard let item = json["item"], item.object != nil else { return .ignore }
                let type = item["type"]?.string ?? item["item_type"]?.string ?? ""
                let id = item["id"]?.string ?? type
                guard let text = Self.text(of: item) else { return .ignore }
                switch type {
                case "agent_message":
                    guard let delta = Self.delta(text, after: &emittedText[id, default: 0]) else { return .ignore }
                    return .event(.text(delta))
                case "reasoning":
                    guard let delta = Self.delta(text, after: &emittedReasoning[id, default: 0]) else { return .ignore }
                    return .event(.reasoning(delta))
                default:
                    return .ignore
                }
            case "turn.completed":
                let usage = json["usage"].flatMap { value -> AIUsage? in
                    guard value.object != nil else { return nil }
                    return AIUsage(inputTokens: value["input_tokens"]?.int, outputTokens: value["output_tokens"]?.int)
                }
                return .completed(usage)
            case "turn.failed":
                return .error(Self.nonEmpty(json["error"]?["message"]?.string, json["message"]?.string)
                              ?? "OpenAI Codex failed.")
            case "error":
                return .error(Self.nonEmpty(json["message"]?.string, json["error"]?["message"]?.string)
                              ?? "OpenAI Codex failed.")
            default:
                return .ignore
            }
        }

        private static func text(of item: JSONValue) -> String? {
            if let text = item["text"]?.string { return text }
            let parts = (item["content"]?.array ?? []).compactMap { $0["text"]?.string ?? $0.string }
            return parts.isEmpty ? nil : parts.joined()
        }

        private static func delta(_ text: String, after emitted: inout Int) -> String? {
            guard text.count > emitted else { return nil }
            let delta = String(text.dropFirst(emitted))
            emitted = text.count
            return delta
        }

        private static func nonEmpty(_ candidates: String?...) -> String? {
            candidates.compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
    }

    static func mapError(_ message: String) -> AIError {
        let lowered = message.lowercased()
        let signIn = ["not logged in", "log in", "login", "sign in", "authenticat", "oauth", "invalid api key",
                      "credential", "unauthorized", "401"]
        if signIn.contains(where: lowered.contains) {
            return .notSignedIn("Sign in to OpenAI from Settings › AI (runs `codex login`).")
        }
        let limits = ["rate limit", "rate_limit", "usage limit", "usage_limit", "limit reached", "quota", "429",
                      "too many requests"]
        if limits.contains(where: lowered.contains) {
            return .rateLimited("OpenAI usage limit reached: \(message)")
        }
        let outages = ["overloaded", "503", "502", "unavailable", "timed out", "timeout", "econnrefused", "network"]
        if outages.contains(where: lowered.contains) {
            return .unavailable("OpenAI Codex is unavailable right now: \(message)")
        }
        return .provider(message)
    }

    public func stream(_ request: ChatRequest) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let executable = executable
        return AsyncThrowingStream { continuation in
            let task = Task {
                var bridgeToken: String?
                var process: OneShotCLIProcess?
                func cleanUp() async {
                    process?.terminate()
                    if let bridgeToken { await CopilotToolBridge.shared.unregister(bridgeToken) }
                }
                do {
                    let workdir = try CodexCLI.prepareWorkdir()
                    var mcpServerURL: URL?
                    if !request.tools.isEmpty {
                        // Codex calls Nemo's tools mid-turn and waits; the consumer runs each one
                        // (with approvals) and resolves it.
                        let (url, token) = try await CopilotToolBridge.shared.register(tools: request.tools) { call in
                            await withCheckedContinuation { reply in
                                continuation.yield(.hostedToolCall(HostedToolCall(call: call) { result, isError in
                                    reply.resume(returning: (result, isError))
                                }))
                            }
                        }
                        bridgeToken = token
                        mcpServerURL = url
                    }
                    // Stop before launching (and billing) if the user cancelled during setup.
                    try Task.checkCancellation()
                    let running = try OneShotCLIProcess(
                        executable: executable,
                        arguments: Self.arguments(model: request.model, mcpServerURL: mcpServerURL),
                        environment: CodexCLI.environment(for: executable, bridgeToken: bridgeToken),
                        workingDirectory: workdir, name: "OpenAI Codex")
                    process = running
                    running.send(TranscriptFlattener.prompt(for: request, includeSystem: true, includeTools: true))

                    let outcome = await withTaskCancellationHandler {
                        var parser = StreamParser()
                        var emittedText = false
                        var completed = false
                        var usage: AIUsage?
                        var failure: String?
                        for await line in running.lines {
                            switch parser.parse(line) {
                            case .event(let event):
                                if case .text = event { emittedText = true }
                                continuation.yield(event)
                            case .completed(let turnUsage):
                                completed = true
                                usage = turnUsage
                            case .error(let message):
                                failure = message
                            case .ignore:
                                break
                            }
                        }
                        return (emittedText: emittedText, completed: completed, usage: usage, failure: failure)
                    } onCancel: {
                        running.terminate()
                    }
                    let status = await running.waitForExit()
                    await cleanUp()
                    if Task.isCancelled {
                        continuation.finish()
                        return
                    }
                    if !outcome.completed {
                        if let failure = outcome.failure { throw Self.mapError(failure) }
                        if !(outcome.emittedText && status == 0) {
                            let detail = running.stderr.text.trimmingCharacters(in: .whitespacesAndNewlines)
                            throw Self.mapError(detail.isEmpty
                                ? "OpenAI Codex exited with status \(status) without replying." : detail)
                        }
                    }
                    if let usage = outcome.usage { continuation.yield(.usage(usage)) }
                    continuation.yield(.done(stopReason: "end_turn"))
                    continuation.finish()
                } catch {
                    await cleanUp()
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
#endif
