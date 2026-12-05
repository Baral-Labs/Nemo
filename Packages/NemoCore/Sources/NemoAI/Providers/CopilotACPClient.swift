#if os(macOS)
import Foundation
import NemoCore
import os

/// Locates the official GitHub Copilot CLI, which Nemo drives over the Agent Client Protocol.
/// Sign-in is handled entirely by the CLI (`copilot login`); Nemo never sees the GitHub token.
public enum CopilotCLI {
    public static let installURL = URL(string: "https://docs.github.com/copilot/how-tos/copilot-cli")!

    static var candidatePaths: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        return ["/opt/homebrew/bin/copilot", "/usr/local/bin/copilot",
                "\(home)/.local/bin/copilot", "\(home)/.npm-global/bin/copilot", "\(home)/.volta/bin/copilot"]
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

    /// Tools are limited to Nemo's bridge (``CopilotToolBridge``), whose calls are pre-approved here
    /// because Nemo asks the user itself. Copilot's own built-in tools are switched off.
    static let baseArguments = ["--acp", "--available-tools=\(CopilotToolBridge.serverName)",
                                "--allow-tool=\(CopilotToolBridge.serverName)",
                                "--disable-builtin-mcps", "--no-custom-instructions"]

    /// Config keys that say which account is signed in. The token itself stays in the Keychain.
    static let signInKeys = ["loggedInUsers", "lastLoggedInUser"]

    /// The user's own Copilot folder (`$COPILOT_HOME`, or `~/.copilot`).
    static func userHome(environment: [String: String]) -> URL {
        if let path = environment["COPILOT_HOME"], !path.isEmpty { return URL(filePath: (path as NSString).expandingTildeInPath) }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".copilot")
    }

    /// Nemo's own Copilot folder. Copilot loads plugins, hooks, extensions, skills and MCP servers from
    /// its home folder, and plugins such as WorkIQ open a browser sign-in for every session, so Nemo's
    /// sessions use an empty folder of their own and none of the user's add-ons start.
    static var isolatedHome: URL {
        URL.applicationSupportDirectory.appending(path: AppIdentity.name).appending(path: "Copilot")
    }

    /// Parses Copilot's `config.json`, which starts with `//` comment lines.
    static func parseConfig(_ text: String) -> [String: JSONValue]? {
        let json = text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        return JSONValue.parse(json)?.object
    }

    /// `ours` with the sign-in keys copied from the user's config, so Copilot picks the same account.
    /// Nothing else is copied; in particular not the installed plugins.
    static func mergingSignIn(from user: [String: JSONValue]?, into ours: [String: JSONValue]?) -> [String: JSONValue] {
        var merged = ours ?? [:]
        for key in signInKeys {
            if let value = user?[key] { merged[key] = value }
        }
        return merged
    }

    /// Creates Nemo's Copilot folder and refreshes its sign-in keys. Returns the folder.
    @discardableResult
    static func prepareIsolatedHome(_ home: URL = isolatedHome, userHome: URL) -> URL {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: home, withIntermediateDirectories: true,
                                         attributes: [.posixPermissions: 0o700])
        let configURL = home.appending(path: "config.json")
        let user = (try? String(contentsOf: userHome.appending(path: "config.json"), encoding: .utf8)).flatMap(parseConfig)
        let ours = (try? String(contentsOf: configURL, encoding: .utf8)).flatMap(parseConfig)
        let merged = mergingSignIn(from: user, into: ours)
        if merged != (ours ?? [:]) || ours == nil {
            try? Data(JSONValue.object(merged).jsonString.utf8).write(to: configURL, options: .atomic)
        }
        return home
    }

    static func environment(for executable: URL, home: URL? = nil) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let extraPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        environment["PATH"] = [executable.deletingLastPathComponent().path(percentEncoded: false), environment["PATH"], extraPath]
            .compactMap { $0 }.joined(separator: ":")
        // "true" would also trust the working folder and load its plugins and hooks.
        environment.removeValue(forKey: "COPILOT_ALLOW_ALL")
        if let home { environment["COPILOT_HOME"] = home.path(percentEncoded: false) }
        return environment
    }
}

/// JSON-RPC 2.0 over newline-delimited stdio to a `copilot --acp` process.
actor ACPConnection {
    struct RPCError: Error {
        var code: Int
        var message: String
    }

    private static let log = Logger(subsystem: AppIdentity.bundleIdentifier, category: "ACP")

    private let process: Process
    private let input: FileHandle
    private let lines: AsyncStream<String>
    private let stderr: TailBuffer
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var sessions: [String: AsyncStream<JSONValue>.Continuation] = [:]
    private(set) var isClosed = false
    private(set) var supportsImages = false
    private(set) var supportsClose = false

    private init(executable: URL, arguments: [String], environment: [String: String], workingDirectory: URL) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        process.environment = environment
        let stdinPipe = Pipe(), stdoutPipe = Pipe(), stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let (lines, continuation) = AsyncStream<String>.makeStream()
        let splitter = LineSplitter { continuation.yield($0) }
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                continuation.finish()
            } else {
                splitter.append(data)
            }
        }
        let stderr = TailBuffer()
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { stderr.append(data) }
        }
        process.terminationHandler = { _ in continuation.finish() }
        try process.run()

        self.process = process
        self.input = stdinPipe.fileHandleForWriting
        self.lines = lines
        self.stderr = stderr
    }

    static func launch(executable: URL) async throws -> ACPConnection {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Nemo-Copilot")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let userHome = CopilotCLI.userHome(environment: ProcessInfo.processInfo.environment)
        let home = CopilotCLI.prepareIsolatedHome(userHome: userHome)
        let connection = try ACPConnection(executable: executable, arguments: CopilotCLI.baseArguments,
                                           environment: CopilotCLI.environment(for: executable, home: home),
                                           workingDirectory: directory)
        await connection.startReading()
        let result = try await connection.request("initialize", [
            "protocolVersion": 1,
            "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
            "clientInfo": ["name": "Nemo", "version": "1.0"],
        ])
        await connection.setCapabilities(result)
        return connection
    }

    private func setCapabilities(_ result: JSONValue) {
        supportsImages = result["agentCapabilities"]?["promptCapabilities"]?["image"]?.bool ?? false
        supportsClose = result["agentCapabilities"]?["sessionCapabilities"]?["close"] != nil
    }

    private func startReading() {
        let lines = lines
        Task { [weak self] in
            for await line in lines { await self?.handle(line) }
            await self?.close()
        }
    }

    func request(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        if isClosed { throw AIError.provider(closedMessage) }
        let id = nextID
        nextID += 1
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do {
                try send(["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params])
            } catch {
                pending.removeValue(forKey: id)
                continuation.resume(throwing: error)
            }
        }
    }

    func notify(_ method: String, _ params: JSONValue) {
        try? send(["jsonrpc": "2.0", "method": .string(method), "params": params])
    }

    /// Streams `session/update` payloads for one session until ``unsubscribe(_:)``.
    func subscribe(_ sessionID: String) -> AsyncStream<JSONValue> {
        let (stream, continuation) = AsyncStream<JSONValue>.makeStream()
        sessions[sessionID] = continuation
        return stream
    }

    func unsubscribe(_ sessionID: String) {
        sessions.removeValue(forKey: sessionID)?.finish()
    }

    func terminate() {
        if process.isRunning { process.terminate() }
        close()
    }

    private var closedMessage: String {
        let detail = stderr.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.isEmpty ? "The Copilot CLI exited unexpectedly." : "The Copilot CLI exited: \(detail.suffix(400))"
    }

    private func send(_ message: JSONValue) throws {
        var data = Data(message.jsonString.utf8)
        data.append(0x0A)
        try input.write(contentsOf: data)
    }

    private func handle(_ line: String) {
        guard let message = JSONValue.parse(line), message.object != nil else { return }
        let method = message["method"]?.string
        if let id = message["id"], let method {
            // Agent → client request. Nemo's own tools are pre-approved and ask the user themselves,
            // so any other permission request is refused, and other requests aren't supported.
            let response: JSONValue = method == "session/request_permission"
                ? ["jsonrpc": "2.0", "id": id, "result": ["outcome": Self.refusal(message["params"]?["options"])]]
                : ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not supported"]]
            try? send(response)
        } else if let method {
            if method == "session/update", let sessionID = message["params"]?["sessionId"]?.string,
               let update = message["params"]?["update"] {
                sessions[sessionID]?.yield(update)
            }
        } else if let id = message["id"]?.int, let continuation = pending.removeValue(forKey: id) {
            if let error = message["error"] {
                continuation.resume(throwing: RPCError(code: error["code"]?.int ?? 0, message: error["message"]?.string ?? "Unknown error"))
            } else {
                continuation.resume(returning: message["result"] ?? .null)
            }
        }
    }

    /// Picks the "reject" option of a permission request, or cancels if there isn't one.
    static func refusal(_ options: JSONValue?) -> JSONValue {
        let reject = options?.array?.first { $0["kind"]?.string == "reject_once" } ?? options?.array?.first { $0["kind"]?.string == "reject_always" }
        if let id = reject?["optionId"]?.string { return ["outcome": "selected", "optionId": .string(id)] }
        return ["outcome": "cancelled"]
    }

    /// Frees a finished session in the warm process. Best effort.
    func closeSession(_ sessionID: String) {
        guard supportsClose, !isClosed else { return }
        Task { _ = try? await request("session/close", ["sessionId": .string(sessionID)]) }
    }

    private func close() {
        guard !isClosed else { return }
        isClosed = true
        let error = AIError.provider(closedMessage)
        Self.log.info("ACP connection closed")
        for continuation in pending.values { continuation.resume(throwing: error) }
        pending.removeAll()
        for continuation in sessions.values { continuation.finish() }
        sessions.removeAll()
    }
}

/// Keeps one warm Copilot process per executable so each prompt doesn't pay the startup cost.
actor CopilotConnectionPool {
    static let shared = CopilotConnectionPool()
    private var connections: [URL: Task<ACPConnection, Error>] = [:]

    func connection(for executable: URL) async throws -> ACPConnection {
        if let existing = connections[executable] {
            if let connection = try? await existing.value, await !connection.isClosed { return connection }
            connections.removeValue(forKey: executable)
        }
        let task = Task { try await ACPConnection.launch(executable: executable) }
        connections[executable] = task
        do {
            return try await task.value
        } catch {
            connections.removeValue(forKey: executable)
            throw error
        }
    }

    /// Drops the warm process, e.g. after the user signs in.
    func reset() async {
        for task in connections.values { if let connection = try? await task.value { await connection.terminate() } }
        connections.removeAll()
    }
}

public struct CopilotACPClient: AIClient {
    public let executable: URL

    public init(executable: URL) {
        self.executable = executable
    }

    /// Restarts the CLI so a fresh `copilot login` takes effect.
    public static func resetConnections() async {
        await CopilotConnectionPool.shared.reset()
    }

    static func mapError(_ error: Error) -> Error {
        guard let rpc = error as? ACPConnection.RPCError else { return error }
        let lowered = rpc.message.lowercased()
        if rpc.code == -32000 || lowered.contains("auth") || lowered.contains("login") || lowered.contains("sign in") {
            return AIError.notSignedIn("Sign in to GitHub Copilot from Settings › AI (runs `copilot login`).")
        }
        return AIError.provider(rpc.message)
    }

    private func newSession(_ connection: ACPConnection, mcpServers: [JSONValue] = []) async throws -> (id: String, result: JSONValue) {
        let cwd = FileManager.default.temporaryDirectory.appending(path: "Nemo-Copilot").path(percentEncoded: false)
        let result = try await connection.request("session/new", ["cwd": .string(cwd), "mcpServers": .array(mcpServers)])
        guard let id = result["sessionId"]?.string else { throw AIError.decoding("session/new returned no sessionId") }
        return (id, result)
    }

    static func parseModels(_ result: JSONValue) -> [AIModelInfo] {
        (result["models"]?["availableModels"]?.array ?? []).compactMap { model in
            model["modelId"]?.string.map { AIModelInfo(id: $0, displayName: model["name"]?.string) }
        }
    }

    public func listModels() async throws -> [AIModelInfo] {
        do {
            let connection = try await CopilotConnectionPool.shared.connection(for: executable)
            let session = try await newSession(connection)
            await connection.closeSession(session.id)
            return Self.parseModels(session.result)
        } catch {
            throw Self.mapError(error)
        }
    }

    static func promptBlocks(for request: ChatRequest, supportsImages: Bool) -> JSONValue {
        let text = TranscriptFlattener.prompt(for: request, includeSystem: true, includeTools: !request.tools.isEmpty)
        var blocks: [JSONValue] = [["type": "text", "text": .string(text)]]
        if supportsImages, let last = request.conversation.last(where: { $0.role == .user }) {
            for image in last.images {
                blocks.append(["type": "image", "mimeType": .string(image.mimeType), "data": .string(image.data.base64EncodedString())])
            }
        }
        return .array(blocks)
    }

    /// Notices the CLI prints into the reply about its tool allowlist, not written by the model.
    static func isCLINotice(_ text: String) -> Bool {
        text.hasPrefix("Info: Disabled tools:") || text.hasPrefix("Info: Unknown tool name in the tool allowlist")
    }

    static func event(for update: JSONValue) -> AIStreamEvent? {
        let text = update["content"]?["text"]?.string ?? ""
        guard !text.isEmpty else { return nil }
        switch update["sessionUpdate"]?.string {
        case "agent_message_chunk": return isCLINotice(text) ? nil : .text(text)
        case "agent_thought_chunk": return .reasoning(text)
        default: return nil
        }
    }

    public func stream(_ request: ChatRequest) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let executable = executable
        return AsyncThrowingStream { continuation in
            let task = Task {
                var bridgeToken: String?
                do {
                    let connection = try await CopilotConnectionPool.shared.connection(for: executable)
                    let answered = OSAllocatedUnfairLock(initialState: false)
                    var servers: [JSONValue] = []
                    if !request.tools.isEmpty {
                        // Copilot calls Nemo's tools mid-turn and waits; the consumer runs each one
                        // (with approvals) and resolves it.
                        let (url, token) = try await CopilotToolBridge.shared.register(tools: request.tools) { call in
                            answered.withLock { $0 = true }
                            return await withCheckedContinuation { reply in
                                continuation.yield(.hostedToolCall(HostedToolCall(call: call) { result, isError in
                                    reply.resume(returning: (result, isError))
                                }))
                            }
                        }
                        bridgeToken = token
                        servers = [CopilotToolBridge.serverConfig(url: url, token: token)]
                    }
                    let (sessionID, session) = try await newSession(connection, mcpServers: servers)
                    defer { Task { await connection.closeSession(sessionID) } }
                    let current = session["models"]?["currentModelId"]?.string
                    if !request.model.isEmpty, request.model != current {
                        _ = try await connection.request("session/set_model", ["sessionId": .string(sessionID), "modelId": .string(request.model)])
                    }
                    // The prompt runs in an unstructured task, so stop here if the user cancelled during setup;
                    // otherwise the request would still be sent and billed.
                    try Task.checkCancellation()
                    let updates = await connection.subscribe(sessionID)
                    let prompt = Self.promptBlocks(for: request, supportsImages: await connection.supportsImages)
                    let prompting = Task { () async throws -> JSONValue in
                        do {
                            let result = try await connection.request("session/prompt", ["sessionId": .string(sessionID), "prompt": prompt])
                            await connection.unsubscribe(sessionID)
                            return result
                        } catch {
                            await connection.unsubscribe(sessionID)
                            throw error
                        }
                    }
                    try await withTaskCancellationHandler {
                        for await update in updates {
                            guard let event = Self.event(for: update) else { continue }
                            if case .text = event { answered.withLock { $0 = true } }
                            continuation.yield(event)
                        }
                        let result = try await prompting.value
                        let stopReason = result["stopReason"]?.string
                        if stopReason != "cancelled", !answered.withLock({ $0 }) {
                            throw AIError.provider("GitHub Copilot finished without replying. Try again, or pick another model.")
                        }
                        let usage = result["usage"]
                        if usage?.object != nil {
                            continuation.yield(.usage(AIUsage(inputTokens: usage?["inputTokens"]?.int, outputTokens: usage?["outputTokens"]?.int)))
                        }
                        continuation.yield(.done(stopReason: stopReason))
                    } onCancel: {
                        Task {
                            await connection.notify("session/cancel", ["sessionId": .string(sessionID)])
                            await connection.unsubscribe(sessionID)
                        }
                    }
                    if let bridgeToken { await CopilotToolBridge.shared.unregister(bridgeToken) }
                    continuation.finish()
                } catch {
                    if let bridgeToken { await CopilotToolBridge.shared.unregister(bridgeToken) }
                    continuation.finish(throwing: Self.mapError(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Splits a byte stream into UTF-8 lines. Called serially from a pipe's readability handler.
private final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()
    private let emit: @Sendable (String) -> Void
    private let lock = NSLock()

    init(emit: @escaping @Sendable (String) -> Void) {
        self.emit = emit
    }

    func append(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            lines.append(String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self))
            buffer.removeSubrange(buffer.startIndex...newline)
        }
        lock.unlock()
        for line in lines where !line.isEmpty { emit(line) }
    }
}

/// Keeps the last few KB of stderr for error messages.
private final class TailBuffer: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        if data.count > 8_192 { data.removeFirst(data.count - 8_192) }
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}
#endif
