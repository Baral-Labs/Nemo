import Foundation
import NemoAgent
import NemoCore
import NemoMCP
import AppKit
import Observation

/// Picks the right transport for a connector.
struct AppMCPTransportFactory: MCPTransportFactory {
    func makeTransport(for server: MCPServerConfig, store: MCPServerStore) throws -> any MCPTransport {
        switch server.kind {
        case .stdio: StdioMCPTransport(server: server, store: store)
        case .http: try HTTPMCPTransport(server: server, store: store)
        }
    }
}

/// The app's view of the configured MCP connectors: owns the store and the manager, and keeps the
/// tool list the agent sees up to date.
@MainActor @Observable
final class MCPService {
    static let shared = MCPService()

    let store: MCPServerStore
    private nonisolated let manager: MCPManager

    /// The connected tools, cached here so the agent can read them without awaiting an actor.
    private(set) var tools: [any AgentTool] = []
    private(set) var statuses: [MCPConnectionStatus] = []
    private(set) var toolsByServer: [UUID: [MCPToolDescriptor]] = [:]
    /// Connectors whose browser sign-in is in progress, and the last sign-in error for each.
    private(set) var signingIn: Set<UUID> = []
    private(set) var signInErrors: [UUID: String] = [:]
    private var signInTasks: [UUID: Task<Void, Never>] = [:]
    private(set) var isStarted = false
    @ObservationIgnored private var startTask: Task<Void, Never>?

    /// Nemo's own tools plus the connected ones, rebuilt only when the connectors change.
    private(set) var registry = AgentServices.builtInRegistry

    private convenience init() {
        self.init(store: MCPServerStore(url: AppPaths.mcpServers, keychain: Keychain()))
    }

    init(store: MCPServerStore) {
        self.store = store
        manager = MCPManager(store: store, factory: AppMCPTransportFactory())
    }

    /// Connect only when a local agent actually needs tools. Concurrent runs share startup.
    func start() async {
        if let startTask { await startTask.value; return }
        guard !isStarted else { return }
        isStarted = true
        let task = Task { @MainActor in
            await observe()
            await manager.connectEnabled()
            await refresh()
        }
        startTask = task
        await task.value
        startTask = nil
    }

    /// Applies configuration changes: connects what's newly enabled, drops the rest.
    func reload() {
        Task { await manager.reload(); await refresh() }
    }

    func reconnect(_ server: MCPServerConfig) {
        Task { await manager.connect(server); await refresh() }
    }

    /// Picks up a change to which of a connector's tools the user allows, without reconnecting.
    func refreshTools(_ id: UUID) {
        Task { await manager.refreshTools(id); await refresh() }
    }

    /// Everything one connector offers, including the tools that are switched off.
    func descriptors(for id: UUID) -> [MCPToolDescriptor] { toolsByServer[id] ?? [] }

    // MARK: - Sign-in

    func isSignedIn(_ id: UUID) -> Bool { store.oauth.isSignedIn(id) }

    /// Signs in to a remote connector in the browser, then connects it. Progress and failures are
    /// published through `signingIn` and `signInErrors`.
    func signIn(_ server: MCPServerConfig) {
        guard !signingIn.contains(server.id) else { return }
        signingIn.insert(server.id)
        signInErrors[server.id] = nil
        let flow = MCPOAuthSignIn(http: URLSessionMCPHTTPClient(), store: store.oauth,
                                  receiver: LoopbackOAuthReceiver()) { url in
            await MainActor.run { NSWorkspace.shared.open(url) }
        }
        signInTasks[server.id] = Task { [weak self] in
            do {
                try await flow.signIn(to: server)
                guard let self else { return }
                signingIn.remove(server.id)
                signInTasks[server.id] = nil
                await manager.connect(store.server(id: server.id) ?? server)
                await refresh()
            } catch {
                guard let self else { return }
                signingIn.remove(server.id)
                signInTasks[server.id] = nil
                if !(error is CancellationError) {
                    signInErrors[server.id] = error.localizedDescription
                }
            }
        }
    }

    func cancelSignIn(_ id: UUID) {
        signInTasks[id]?.cancel()
    }

    /// Forgets the stored sign-in and drops the connection; the connector then asks for a new sign-in.
    func signOut(_ server: MCPServerConfig) {
        signInTasks[server.id]?.cancel()
        signInErrors[server.id] = nil
        store.oauth.clear(for: server.id)
        Task { await manager.connect(server); await refresh() }
    }

    // MARK: - Catalog and import

    /// Adds a catalog connector with the credentials the user supplied, and connects it.
    @discardableResult
    func add(_ entry: MCPCatalogEntry, token: String = "", clientID: String = "", clientSecret: String = "") -> MCPServerConfig {
        let server = entry.makeServer(oauthClientID: clientID)
        store.save(server)
        if let secret = entry.secret(forToken: token) {
            store.setSecret(secret.value, for: secret.key, server: server)
        }
        let trimmedSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if entry.needsOwnOAuthApp, !trimmedSecret.isEmpty {
            store.oauth.setClientSecret(trimmedSecret, for: server.id)
        }
        let saved = store.server(id: server.id) ?? server
        if saved.isUsable { reconnect(saved) }
        return saved
    }

    /// Creates connectors from pasted `mcpServers` JSON.
    func importServers(_ result: MCPConfigImporter.Result) -> [MCPServerConfig] {
        let created = MCPConfigImporter.apply(result, to: store)
        reload()
        return created
    }

    func disconnect(_ id: UUID) {
        Task { await manager.disconnect(id); await refresh() }
    }

    /// Stops every connector on the way out. Called from `applicationWillTerminate`, which can't
    /// await, so it waits briefly rather than leaving child processes behind.
    nonisolated func shutDown(timeout: TimeInterval = 2) {
        let finished = DispatchSemaphore(value: 0)
        let manager = manager
        Task.detached {
            await manager.disconnectAll()
            finished.signal()
        }
        _ = finished.wait(timeout: .now() + timeout)
    }

    private func observe() async {
        await manager.onToolsChanged { [weak self] in
            Task { @MainActor in await self?.refresh() }
        }
    }

    private func refresh() async {
        let tools = await manager.tools()
        let statuses = await manager.statuses()
        let descriptors = await manager.descriptors()
        self.tools = tools
        self.statuses = statuses
        toolsByServer = descriptors
        registry = ToolRegistry(AgentServices.builtInRegistry.tools + tools)
    }
}
