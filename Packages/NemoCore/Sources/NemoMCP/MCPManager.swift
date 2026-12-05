import Foundation
import NemoAgent
import NemoAI
import OSLog

/// Builds the transport for a server. The app supplies this because a stdio transport needs
/// `Process`, which doesn't exist on iOS, while everything else here is platform-independent.
public protocol MCPTransportFactory: Sendable {
    func makeTransport(for server: MCPServerConfig, store: MCPServerStore) throws -> any MCPTransport
}

/// What the UI shows for one configured server.
public struct MCPConnectionStatus: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var state: MCPClient.State
    public var toolCount: Int

    public var isConnected: Bool { state.isConnected }
    public var error: String? { if case .failed(let message) = state { message } else { nil } }
    public var needsSignIn: Bool { if case .needsSignIn = state { true } else { false } }
    /// The message to show beside a connector that wants a sign-in.
    public var signInMessage: String? { if case .needsSignIn(let message) = state { message } else { nil } }
}

/// Owns one client per enabled server and turns their tools into agent tools.
public actor MCPManager {
    private struct Connection {
        var client: MCPClient
        var tools: [MCPAgentTool]
        var state: MCPClient.State
        /// Everything the server offers, including the tools the user turned off, so Settings can
        /// list them.
        var descriptors: [MCPToolDescriptor] = []
    }

    private let store: MCPServerStore
    private let factory: any MCPTransportFactory
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Nemo", category: "mcp")

    private var connections: [UUID: Connection] = [:]
    private var observers: [@Sendable () -> Void] = []

    public init(store: MCPServerStore, factory: any MCPTransportFactory) {
        self.store = store
        self.factory = factory
    }

    /// Called whenever the tool set changes, so the agent's registry can be rebuilt.
    public func onToolsChanged(_ handler: @escaping @Sendable () -> Void) {
        observers.append(handler)
    }

    /// Every tool from every connected server, minus the ones the user turned off.
    public func tools() -> [any AgentTool] {
        connections.values.flatMap(\.tools)
    }

    /// Everything each server offers, whether or not the user has it switched on.
    public func descriptors() -> [UUID: [MCPToolDescriptor]] {
        connections.mapValues(\.descriptors)
    }

    public func statuses() -> [MCPConnectionStatus] {
        store.all().map { server in
            let connection = connections[server.id]
            return MCPConnectionStatus(
                id: server.id, name: server.name,
                state: connection?.state ?? .idle,
                toolCount: connection?.tools.count ?? 0)
        }
    }

    // MARK: - Lifecycle

    /// Connects every enabled server, in parallel, and ignores the ones that fail.
    public func connectEnabled() async {
        let servers = store.all().filter { $0.isEnabled && $0.isUsable }
        await withTaskGroup(of: Void.self) { group in
            for server in servers where connections[server.id] == nil {
                group.addTask { await self.connect(server) }
            }
        }
        notify()
    }

    /// Connects one server, replacing any existing connection to it.
    public func connect(_ server: MCPServerConfig) async {
        await close(server.id, notifying: false)
        guard server.isUsable else {
            connections[server.id] = Connection(
                client: MCPClient(transport: NullTransport()), tools: [],
                state: .failed("This connector isn't configured yet."))
            notify()
            return
        }

        do {
            let transport = try factory.makeTransport(for: server, store: store)
            let client = MCPClient(transport: transport)
            connections[server.id] = Connection(client: client, tools: [], state: .connecting)
            let info = try await client.connect()
            await client.onToolsChanged { [weak self] in
                Task { await self?.refreshTools(server.id) }
            }
            connections[server.id] = Connection(client: client, tools: [], state: .connected(info))
            await refreshTools(server.id, notifying: false)
            log.info("Connected to MCP server \(server.name, privacy: .public)")
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            let failed: MCPClient.State = error is MCPAuthRequired ? .needsSignIn(message) : .failed(message)
            connections[server.id] = Connection(
                client: MCPClient(transport: NullTransport()), tools: [], state: failed)
            log.error("MCP server \(server.name, privacy: .public) failed: \(message, privacy: .public)")
        }
        notify()
    }

    public func disconnect(_ id: UUID) async {
        await close(id, notifying: true)
    }

    public func disconnectAll() async {
        for id in connections.keys { await close(id, notifying: false) }
        notify()
    }

    /// Re-reads the saved configuration: connects what's newly enabled, drops what isn't.
    public func reload() async {
        let servers = store.all()
        let wanted = Set(servers.filter { $0.isEnabled && $0.isUsable }.map(\.id))
        for id in connections.keys where !wanted.contains(id) {
            await close(id, notifying: false)
        }
        await connectEnabled()
    }

    private func close(_ id: UUID, notifying: Bool) async {
        guard let connection = connections.removeValue(forKey: id) else { return }
        await connection.client.disconnect()
        if notifying { notify() }
    }

    // MARK: - Tools

    /// Re-reads one server's tools, picking up a change to which ones the user allows.
    public func refreshTools(_ id: UUID) async {
        await refreshTools(id, notifying: true)
    }

    private func refreshTools(_ id: UUID, notifying: Bool = true) async {
        guard let connection = connections[id], let server = store.server(id: id) else { return }
        do {
            var descriptors = try await connection.client.listTools()
            let client = connection.client
            let remote = Set(descriptors.map(\.name))
            let builtin = (connection.state.info.map(MCPBuiltinTools.descriptors) ?? []).filter { !remote.contains($0.name) }
            let builtinNames = Set(builtin.map(\.name))
            descriptors += builtin
            let tools = descriptors
                .filter { !server.disabledTools.contains($0.name) }
                .map { descriptor in
                    MCPAgentTool(descriptor: descriptor, server: server) { name, arguments in
                        if builtinNames.contains(name) {
                            return try await MCPBuiltinTools.run(name, arguments: arguments, client: client)
                        }
                        return try await client.callTool(name, arguments: arguments)
                    }
                }
            connections[id]?.tools = tools
            connections[id]?.descriptors = descriptors
        } catch {
            log.error("Listing tools for \(server.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            connections[id]?.tools = []
        }
        if notifying { notify() }
    }

    private func notify() {
        for observer in observers { observer() }
    }
}

/// Stands in for a connection that was never opened, so a failed entry still has a client.
private struct NullTransport: MCPTransport {
    func start() async throws -> AsyncStream<JSONValue> { AsyncStream { $0.finish() } }
    func send(_ message: JSONValue) async throws {}
    func close() async {}
}
