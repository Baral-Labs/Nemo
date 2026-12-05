import Foundation
import NemoAI

/// Talks to one MCP server over a transport.
///
/// The actor owns every request in flight. When the transport's stream ends — the process exited,
/// the socket dropped, `disconnect()` was called — every waiting caller is failed rather than left
/// hanging, which is the failure mode that matters most here: a stuck tool call blocks the agent loop.
public actor MCPClient {
    public enum State: Sendable, Equatable {
        case idle
        case connecting
        case connected(MCPServerInfo)
        case failed(String)
        /// The server wants an OAuth sign-in Nemo doesn't have (or no longer has).
        case needsSignIn(String)

        public var info: MCPServerInfo? { if case .connected(let info) = self { info } else { nil } }
        public var isConnected: Bool { info != nil }
    }

    private let transport: any MCPTransport
    private let requestTimeout: Duration

    private var state: State = .idle
    private var nextID = 1
    private var pending: [MCP.RequestID: CheckedContinuation<JSONValue, any Error>] = [:]
    private var readLoop: Task<Void, Never>?
    /// Called when the server says its tool list changed, so the registry can be rebuilt.
    private var onToolsChanged: (@Sendable () -> Void)?
    /// Resource and prompt lists, kept until the server says they changed.
    private var resourceCache: [MCPResource]?
    private var templateCache: [MCPResourceTemplate]?
    private var promptCache: [MCPPrompt]?

    public init(transport: any MCPTransport, requestTimeout: Duration = .seconds(60)) {
        self.transport = transport
        self.requestTimeout = requestTimeout
    }

    public var currentState: State { state }

    public func onToolsChanged(_ handler: @escaping @Sendable () -> Void) {
        onToolsChanged = handler
    }

    // MARK: - Lifecycle

    /// Starts the transport and performs the MCP handshake.
    @discardableResult
    public func connect() async throws -> MCPServerInfo {
        if let info = state.info { return info }
        state = .connecting
        let messages: AsyncStream<JSONValue>
        do {
            messages = try await transport.start()
        } catch {
            state = .failed(error.localizedDescription)
            throw error
        }

        readLoop = Task { [weak self] in
            for await message in messages {
                await self?.handle(message)
            }
            await self?.transportEnded()
        }

        do {
            let result = try await send("initialize", [
                "protocolVersion": .string(MCP.protocolVersion),
                "capabilities": ["tools": .object([:])],
                "clientInfo": ["name": .string(MCP.clientName), "version": .string(MCP.clientVersion)],
            ])
            let info = MCPServerInfo(result)
            state = .connected(info)
            try? await transport.send(MCP.notification(method: "notifications/initialized", parameters: nil))
            return info
        } catch {
            // A half-open connection is worse than none: tear it down so the UI can offer a retry.
            await disconnect(reason: error.localizedDescription)
            if let required = error as? MCPAuthRequired { state = .needsSignIn(required.message) }
            throw error
        }
    }

    public func disconnect() async {
        await disconnect(reason: nil)
    }

    private func disconnect(reason: String?) async {
        readLoop?.cancel()
        readLoop = nil
        await transport.close()
        failPending(reason ?? "The connection was closed.")
        state = reason.map { .failed($0) } ?? .idle
    }

    private func transportEnded() {
        guard state != .idle else { return }
        failPending("The server stopped responding.")
        if state.isConnected || state == .connecting {
            state = .failed("The server stopped responding.")
        }
    }

    private func failPending(_ message: String) {
        let waiting = pending
        pending.removeAll()
        for continuation in waiting.values {
            continuation.resume(throwing: MCP.Failure(code: 0, message: message))
        }
    }

    // MARK: - Requests

    /// Lists the server's tools, following `nextCursor` pages.
    public func listTools() async throws -> [MCPToolDescriptor] {
        var tools: [MCPToolDescriptor] = []
        var cursor: String?
        // Bounded so a server that always returns the same cursor can't loop forever.
        for _ in 0..<50 {
            let parameters: JSONValue = cursor.map { ["cursor": .string($0)] } ?? .object([:])
            let result = try await send("tools/list", parameters)
            tools += (result["tools"]?.array ?? []).compactMap(MCPToolDescriptor.init)
            guard let next = result["nextCursor"]?.string, !next.isEmpty, next != cursor else { break }
            cursor = next
        }
        return tools
    }

    // MARK: - Resources and prompts

    /// Pages through a list method, bounded in pages and in items so a hostile server can't run us out of memory.
    private func paginate<Item>(_ method: String, key: String, parse: (JSONValue) -> Item?) async throws -> [Item] {
        var items: [Item] = []
        var cursor: String?
        for _ in 0..<50 {
            let parameters: JSONValue = cursor.map { ["cursor": .string($0)] } ?? .object([:])
            let result = try await send(method, parameters)
            items += (result[key]?.array ?? []).compactMap(parse)
            guard items.count < MCPLimits.maxListItems, let next = result["nextCursor"]?.string,
                  !next.isEmpty, next != cursor else { break }
            cursor = next
        }
        return Array(items.prefix(MCPLimits.maxListItems))
    }

    private func require(_ capability: KeyPath<MCPServerInfo, Bool>, _ what: String) throws {
        guard let info = state.info else { throw MCP.Failure(code: 0, message: "The server isn't connected.") }
        guard info[keyPath: capability] else { throw MCP.Failure(code: 0, message: "This server doesn't offer \(what).") }
    }

    public func listResources() async throws -> [MCPResource] {
        try require(\.hasResources, "resources")
        if let resourceCache { return resourceCache }
        let items = try await paginate("resources/list", key: "resources", parse: MCPResource.init)
        resourceCache = items
        return items
    }

    public func listResourceTemplates() async throws -> [MCPResourceTemplate] {
        try require(\.hasResources, "resources")
        if let templateCache { return templateCache }
        let items = try await paginate("resources/templates/list", key: "resourceTemplates", parse: MCPResourceTemplate.init)
        templateCache = items
        return items
    }

    public func readResource(uri: String) async throws -> [MCPResourceContent] {
        try require(\.hasResources, "resources")
        let result = try await send("resources/read", ["uri": .string(uri)])
        return (result["contents"]?.array ?? []).compactMap(MCPResourceContent.init)
    }

    public func listPrompts() async throws -> [MCPPrompt] {
        try require(\.hasPrompts, "prompts")
        if let promptCache { return promptCache }
        let items = try await paginate("prompts/list", key: "prompts", parse: MCPPrompt.init)
        promptCache = items
        return items
    }

    public func getPrompt(name: String, arguments: [String: String]) async throws -> MCPPromptResult {
        try require(\.hasPrompts, "prompts")
        let result = try await send("prompts/get", [
            "name": .string(name),
            "arguments": .object(arguments.mapValues { .string($0) }),
        ])
        return MCPPromptResult(result)
    }

    public func callTool(_ name: String, arguments: JSONValue) async throws -> MCPToolResult {
        let result = try await send("tools/call", [
            "name": .string(name),
            "arguments": arguments.object != nil ? arguments : .object([:]),
        ])
        return MCPToolResult(result)
    }

    /// Sends a request and waits for its answer, failing after `requestTimeout`.
    private func send(_ method: String, _ parameters: JSONValue?) async throws -> JSONValue {
        let id = MCP.RequestID.number(nextID)
        nextID += 1

        let timeout = Task { [requestTimeout] in
            try? await Task.sleep(for: requestTimeout)
            guard !Task.isCancelled else { return }
            self.timedOut(id, method: method)
        }
        defer { timeout.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
                Task {
                    do {
                        try await transport.send(MCP.request(id: id, method: method, parameters: parameters))
                    } catch {
                        resume(id, with: .failure(error))
                    }
                }
            }
        } onCancel: {
            Task { await self.resume(id, with: .failure(CancellationError())) }
        }
    }

    private func timedOut(_ id: MCP.RequestID, method: String) {
        resume(id, with: .failure(MCP.Failure(code: 0, message: "\(method) timed out.")))
    }

    /// Resumes a waiting caller at most once: removing it from `pending` is the guard.
    private func resume(_ id: MCP.RequestID, with result: Result<JSONValue, any Error>) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(with: result)
    }

    // MARK: - Incoming

    private func handle(_ message: JSONValue) async {
        guard let incoming = MCP.Incoming(message) else { return }
        switch incoming {
        case .response(let id, let result):
            resume(id, with: result.mapError { $0 as any Error })
        case .notification(let method, _):
            switch method {
            case "notifications/tools/list_changed": onToolsChanged?()
            case "notifications/resources/list_changed":
                resourceCache = nil
                templateCache = nil
            case "notifications/prompts/list_changed": promptCache = nil
            default: break
            }
        case .request(let id, _):
            // Nemo offers no server-callable capabilities yet; answering keeps the server from waiting.
            try? await transport.send(MCP.errorResponse(id: id, code: -32601, message: "Method not found."))
        }
    }
}

extension MCP {
    /// Reported to servers in the handshake.
    public static var clientVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
}
