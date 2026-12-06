#if os(macOS)
import Foundation
import NemoCore
import os

/// Locates Claude Code (`claude`), which Nemo drives in print mode to use the user's Claude subscription.
/// Sign-in is handled entirely by the CLI (`claude auth login`); Nemo never sees the OAuth token.
public enum ClaudeCLI {
    public static let installURL = URL(string: "https://docs.anthropic.com/en/docs/claude-code/overview")!

    static var candidatePaths: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                "\(home)/.npm-global/bin/claude", "\(home)/.volta/bin/claude"]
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
        "'\(executable.path(percentEncoded: false).replacingOccurrences(of: "'", with: "'\\''"))' auth login"
    }

    public struct AuthStatus: Sendable, Equatable {
        public let loggedIn: Bool
        public let email: String?
        public let authMethod: String?
        public let subscriptionType: String?

        public init(loggedIn: Bool, email: String? = nil, authMethod: String? = nil, subscriptionType: String? = nil) {
            self.loggedIn = loggedIn
            self.email = email
            self.authMethod = authMethod
            self.subscriptionType = subscriptionType
        }
    }

    /// Parses `claude auth status` JSON. Text before the JSON object is skipped.
    static func parseAuthStatus(_ data: Data) -> AuthStatus? {
        let text = String(decoding: data, as: UTF8.self)
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let json = JSONValue.parse(String(text[start...end])), json.object != nil,
              let loggedIn = json["loggedIn"]?.bool else { return nil }
        return AuthStatus(loggedIn: loggedIn, email: json["email"]?.string,
                          authMethod: json["authMethod"]?.string, subscriptionType: json["subscriptionType"]?.string)
    }

    /// Runs `claude auth status`. Returns nil when the CLI fails, times out, or prints something unexpected.
    public static func checkAuthStatus(executable: URL) async -> AuthStatus? {
        guard let process = try? OneShotCLIProcess(executable: executable, arguments: ["auth", "status"],
                                                   environment: environment(for: executable),
                                                   workingDirectory: try prepareWorkdir(),
                                                   name: "Claude Code") else { return nil }
        process.send(nil)
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            process.terminate()
        }
        var output = ""
        for await line in process.lines { output += line + "\n" }
        _ = await process.waitForExit()
        timeout.cancel()
        return parseAuthStatus(Data(output.utf8))
    }

    /// PATH gains the CLI's folder and the usual bin folders (Node lives there). API-key variables are
    /// removed so Claude Code uses the subscription sign-in rather than billing a key from the shell.
    static func environment(for executable: URL,
                            base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = base
        let extraPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        let folder = (executable.path(percentEncoded: false) as NSString).deletingLastPathComponent
        environment["PATH"] = [folder, base["PATH"], extraPath]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ":")
        environment.removeValue(forKey: "ANTHROPIC_API_KEY")
        environment.removeValue(forKey: "ANTHROPIC_AUTH_TOKEN")
        environment["ENABLE_TOOL_SEARCH"] = "false"
        return environment
    }

    /// An empty working folder, so Claude Code doesn't pick up a project's CLAUDE.md or settings.
    static var isolatedWorkdir: URL {
        URL.applicationSupportDirectory.appending(path: AppIdentity.name).appending(path: "Claude")
    }

    @discardableResult
    static func prepareWorkdir(_ directory: URL = isolatedWorkdir) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }

    /// Writes the MCP config to a 0600 file so the bridge token never appears in the process arguments.
    static func writeMCPConfig(url: URL, token: String, in directory: URL = isolatedWorkdir) throws -> URL {
        let file = try prepareWorkdir(directory).appending(path: "mcp-\(UUID().uuidString).json")
        let data = Data(ClaudeCLIClient.mcpConfigJSON(url: url, token: token).utf8)
        guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: data,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw AIError.unavailable("Couldn't write Claude Code's tool configuration.")
        }
        return file
    }
}

/// A one-shot CLI subprocess (`claude`, `codex`) with line-split stdout and a stderr tail.
final class OneShotCLIProcess: @unchecked Sendable {
    let lines: AsyncStream<String>
    let stderr = TailBuffer()
    private let process = Process()
    private let input: FileHandle
    private let exit: AsyncStream<Int32>

    init(executable: URL, arguments: [String], environment: [String: String], workingDirectory: URL,
         name: String) throws {
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = workingDirectory
        let stdinPipe = Pipe(), stdoutPipe = Pipe(), stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        input = stdinPipe.fileHandleForWriting

        let (lines, lineContinuation) = AsyncStream<String>.makeStream()
        self.lines = lines
        let splitter = LineSplitter { lineContinuation.yield($0) }
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                splitter.append(Data([0x0A]))
                lineContinuation.finish()
            } else {
                splitter.append(data)
            }
        }
        let stderr = stderr
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { stderr.append(data) }
        }
        let (exit, exitContinuation) = AsyncStream<Int32>.makeStream()
        self.exit = exit
        process.terminationHandler = { process in
            exitContinuation.yield(process.terminationStatus)
            exitContinuation.finish()
        }
        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            lineContinuation.finish()
            throw AIError.unavailable("Couldn't start \(name): \(error.localizedDescription)")
        }
    }

    /// Writes `text` (if any) to stdin and closes it.
    func send(_ text: String?) {
        if let text { try? input.write(contentsOf: Data(text.utf8)) }
        try? input.close()
    }

    func terminate() {
        if process.isRunning { process.terminate() }
    }

    func waitForExit() async -> Int32 {
        for await status in exit { return status }
        return process.terminationStatus
    }
}

/// Claude via the user's Claude subscription, through Claude Code in print mode (`claude -p`).
/// Claude Code's own tools are off; Nemo's tools are offered over ``CopilotToolBridge``'s MCP endpoint.
public struct ClaudeCLIClient: AIClient {
    public let executable: URL

    public init(executable: URL) {
        self.executable = executable
    }

    static let models: [AIModelInfo] = [
        AIModelInfo(id: "sonnet", displayName: "Claude Sonnet (latest)"),
        AIModelInfo(id: "opus", displayName: "Claude Opus (latest)"),
        AIModelInfo(id: "haiku", displayName: "Claude Haiku (latest)"),
    ]

    public func listModels() async throws -> [AIModelInfo] { Self.models }

    static func arguments(model: String, systemPrompt: String?, mcpConfigPath: String?) -> [String] {
        var arguments = ["-p", "--disable-slash-commands", "--setting-sources", "", "--no-session-persistence",
                         "--tools", "", "--strict-mcp-config",
                         "--output-format", "stream-json", "--verbose", "--include-partial-messages"]
        if !model.isEmpty { arguments += ["--model", model] }
        if let systemPrompt, !systemPrompt.isEmpty { arguments += ["--system-prompt", systemPrompt] }
        if let mcpConfigPath {
            arguments += ["--mcp-config", mcpConfigPath, "--allowedTools", "mcp__\(CopilotToolBridge.serverName)__*",
                          "--permission-mode", "dontAsk"]
        }
        return arguments
    }

    static func mcpConfigJSON(url: URL, token: String) -> String {
        JSONValue.object(["mcpServers": .object([CopilotToolBridge.serverName: .object([
            "type": "http",
            "url": .string(url.absoluteString),
            "headers": .object(["Authorization": .string("Bearer \(token)")]),
        ])])]).jsonString
    }

    enum StreamAction: Equatable {
        case event(AIStreamEvent)
        case finalResult(String, usage: AIUsage? = nil, stopReason: String? = nil)
        case error(String)
        case ignore
    }

    /// Interprets one NDJSON line of `--output-format stream-json`.
    static func parseStreamLine(_ line: String) -> StreamAction {
        guard let json = JSONValue.parse(line), json.object != nil else { return .ignore }
        switch json["type"]?.string {
        case "stream_event":
            guard let event = json["event"], event["type"]?.string == "content_block_delta",
                  let delta = event["delta"] else { return .ignore }
            switch delta["type"]?.string {
            case "text_delta":
                guard let text = delta["text"]?.string, !text.isEmpty else { return .ignore }
                return .event(.text(text))
            case "thinking_delta":
                guard let thinking = delta["thinking"]?.string, !thinking.isEmpty else { return .ignore }
                return .event(.reasoning(thinking))
            default:
                return .ignore
            }
        case "result":
            let subtype = json["subtype"]?.string ?? ""
            if json["is_error"]?.bool == true || subtype.hasPrefix("error") {
                if let message = json["result"]?.string, !message.isEmpty { return .error(message) }
                let errors = (json["errors"]?.array ?? []).compactMap(\.string).filter { !$0.isEmpty }
                if !errors.isEmpty { return .error(errors.joined(separator: "\n")) }
                return .error(subtype.isEmpty ? "Claude Code failed." : "Claude Code failed (\(subtype)).")
            }
            let usage = json["usage"].flatMap { value -> AIUsage? in
                guard value.object != nil else { return nil }
                return AIUsage(inputTokens: value["input_tokens"]?.int, outputTokens: value["output_tokens"]?.int)
            }
            return .finalResult(json["result"]?.string ?? "", usage: usage, stopReason: json["stop_reason"]?.string)
        default:
            return .ignore
        }
    }

    static func mapError(_ message: String) -> AIError {
        let lowered = message.lowercased()
        let signIn = ["not logged in", "log in", "login", "sign in", "authenticat", "oauth", "invalid api key",
                      "credential", "unauthorized", "401"]
        if signIn.contains(where: lowered.contains) {
            return .notSignedIn("Sign in to Claude from Settings › AI (runs `claude auth login`).")
        }
        let limits = ["rate limit", "rate_limit", "usage limit", "limit reached", "quota", "429", "too many requests"]
        if limits.contains(where: lowered.contains) {
            return .rateLimited("Claude usage limit reached: \(message)")
        }
        let outages = ["overloaded", "529", "503", "unavailable", "timed out", "timeout", "econnrefused", "network"]
        if outages.contains(where: lowered.contains) {
            return .unavailable("Claude is unavailable right now: \(message)")
        }
        return .provider(message)
    }

    public func stream(_ request: ChatRequest) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let executable = executable
        return AsyncThrowingStream { continuation in
            let task = Task {
                var bridgeToken: String?
                var configFile: URL?
                var process: OneShotCLIProcess?
                func cleanUp() async {
                    process?.terminate()
                    if let bridgeToken { await CopilotToolBridge.shared.unregister(bridgeToken) }
                    if let configFile { try? FileManager.default.removeItem(at: configFile) }
                }
                do {
                    let workdir = try ClaudeCLI.prepareWorkdir()
                    if !request.tools.isEmpty {
                        // Claude Code calls Nemo's tools mid-turn and waits; the consumer runs each one
                        // (with approvals) and resolves it.
                        let (url, token) = try await CopilotToolBridge.shared.register(tools: request.tools) { call in
                            await withCheckedContinuation { reply in
                                continuation.yield(.hostedToolCall(HostedToolCall(call: call) { result, isError in
                                    reply.resume(returning: (result, isError))
                                }))
                            }
                        }
                        bridgeToken = token
                        configFile = try ClaudeCLI.writeMCPConfig(url: url, token: token, in: workdir)
                    }
                    // Stop before launching (and billing) if the user cancelled during setup.
                    try Task.checkCancellation()
                    let arguments = Self.arguments(model: request.model, systemPrompt: request.combinedSystem,
                                                   mcpConfigPath: configFile?.path(percentEncoded: false))
                    let running = try OneShotCLIProcess(executable: executable, arguments: arguments,
                                                        environment: ClaudeCLI.environment(for: executable),
                                                        workingDirectory: workdir, name: "Claude Code")
                    process = running
                    let prompt = TranscriptFlattener.prompt(for: request, includeSystem: false, includeTools: true)
                    running.send(prompt)

                    let outcome = await withTaskCancellationHandler {
                        var emittedText = false
                        var result: (usage: AIUsage?, stopReason: String?)?
                        var failure: String?
                        for await line in running.lines {
                            switch Self.parseStreamLine(line) {
                            case .event(let event):
                                if case .text = event { emittedText = true }
                                continuation.yield(event)
                            case .finalResult(let text, let usage, let stopReason):
                                if !emittedText, !text.isEmpty {
                                    emittedText = true
                                    continuation.yield(.text(text))
                                }
                                result = (usage, stopReason)
                            case .error(let message):
                                failure = message
                            case .ignore:
                                break
                            }
                        }
                        return (result: result, failure: failure)
                    } onCancel: {
                        running.terminate()
                    }
                    let status = await running.waitForExit()
                    await cleanUp()
                    if Task.isCancelled {
                        continuation.finish()
                        return
                    }
                    if let failure = outcome.failure { throw Self.mapError(failure) }
                    guard let result = outcome.result else {
                        let detail = running.stderr.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        throw Self.mapError(detail.isEmpty ? "Claude Code exited with status \(status) without replying." : detail)
                    }
                    if let usage = result.usage { continuation.yield(.usage(usage)) }
                    continuation.yield(.done(stopReason: result.stopReason ?? "end_turn"))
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
