import Foundation

public protocol HermesSocket: Sendable {
    func receive() async throws -> URLSessionWebSocketTask.Message
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    func cancel() async
}

struct HermesNativeSocket: HermesSocket {
    let task: URLSessionWebSocketTask
    func receive() async throws -> URLSessionWebSocketTask.Message { try await task.receive() }
    func send(_ message: URLSessionWebSocketTask.Message) async throws { try await task.send(message) }
    func cancel() async { task.cancel(with: .normalClosure, reason: nil) }
}

/// A shared socket with the Hermex ready/capabilities handshake and JSON-RPC framing.
@MainActor public final class HermesGateway {
    public struct Options {
        public var rpcDeadline: Duration
        public var heartbeatInterval: Duration
        public var silenceInterval: Duration
        public var socketFactory: (@MainActor (URLRequest) -> any HermesSocket)?
        let now: @Sendable () -> ContinuousClock.Instant
        let automaticHeartbeat: Bool

        public init(rpcDeadline: Duration = .seconds(30), heartbeatInterval: Duration = .seconds(15),
                    silenceInterval: Duration = .seconds(45),
                    socketFactory: (@MainActor (URLRequest) -> any HermesSocket)? = nil) {
            self.init(rpcDeadline: rpcDeadline, heartbeatInterval: heartbeatInterval, silenceInterval: silenceInterval,
                      socketFactory: socketFactory, now: { ContinuousClock().now }, automaticHeartbeat: true)
        }

        init(rpcDeadline: Duration = .seconds(30), heartbeatInterval: Duration = .seconds(15),
             silenceInterval: Duration = .seconds(45), socketFactory: (@MainActor (URLRequest) -> any HermesSocket)?,
             now: @escaping @Sendable () -> ContinuousClock.Instant, automaticHeartbeat: Bool) {
            self.rpcDeadline = rpcDeadline
            self.heartbeatInterval = heartbeatInterval
            self.silenceInterval = silenceInterval
            self.socketFactory = socketFactory
            self.now = now
            self.automaticHeartbeat = automaticHeartbeat
        }
    }

    public enum State: Equatable, Sendable { case closed, connecting, connected, stale }
    public private(set) var state: State = .closed
    public private(set) var replayEpoch: String?
    public private(set) var speaksCanonicalProtocol = false
    private let connection: HermesConnection
    private let profile: String?
    private let options: Options
    private var socket: (any HermesSocket)?
    private var opening: Task<Void, Error>?
    private var reader: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    /// True only after all socket-owned work has been retired.
    public var isQuiescent: Bool { socket == nil && opening == nil && reader == nil && heartbeat == nil && pending.isEmpty }
    private var generation = 0
    var socketGeneration: Int { generation }
    private var nextID = 0
    private var beat = 0
    private var lastFrame = ContinuousClock().now
    private struct Pending {
        let continuation: CheckedContinuation<HermesJSON, Error>
        let deadline: Task<Void, Never>
        var method = ""
    }
    private var pending: [Int: Pending] = [:]
    private var observers: [UUID: @MainActor (HermesJSON) -> Void] = [:]
    private var disconnectObservers: [UUID: @MainActor (Error) -> Void] = [:]
    private struct SubscriptionKey: Hashable { let profile: String; let sessionID: String }
    private struct Subscription { var id: String; var holders: Set<UUID> }
    private var subscriptions: [SubscriptionKey: Subscription] = [:]
    private var attaching: Set<UUID> = []

    init(connection: HermesConnection, profile: String?, options: Options) {
        self.connection = connection
        self.profile = profile
        self.options = options
    }

    public func connect() async throws {
        if state == .connected { return }
        let task: Task<Void, Error>
        if let opening { task = opening }
        else {
            let owner = generation
            state = .connecting
            task = Task { @MainActor in
                do {
                    try await self.open(generation: owner)
                    guard self.generation == owner else { throw HermesError.stale }
                    self.opening = nil
                    self.state = .connected
                } catch {
                    if self.generation == owner { self.end(error, state: .stale) }
                    throw error
                }
            }
            opening = task
        }
        try await task.value
    }

    private func open(generation owner: Int) async throws {
        let request = try await connection.gatewayUpgrade(profile: profile)
        guard generation == owner else { throw HermesError.stale }
        let socket = options.socketFactory?(request) ?? connection.nativeSocket(request)
        self.socket = socket
        lastFrame = options.now()
        startHeartbeat(generation: owner)
        let ready = try await Self.receive(socket)
        guard generation == owner else { throw HermesError.stale }
        lastFrame = options.now()
        guard ready["method"].text == "event", ready["params"]["type"].text == "gateway.ready",
              let epoch = ready["params"]["payload"]["replay_epoch"].text, !epoch.isEmpty else {
            throw HermesError.unsupported
        }
        replayEpoch = epoch
        speaksCanonicalProtocol = ready["params"]["payload"]["session_authority"].flag == true
        startReader(socket, generation: owner)
        do { _ = try await call(.clientCapabilities) }
        catch HermesError.rejected { /* Older hosts can lack this method. */ }
        guard generation == owner else { throw HermesError.stale }
    }

    public func call(_ call: HermesCall) async throws -> HermesJSON {
        guard let socket, !Task.isCancelled else { throw HermesError.stale }
        let params = try call.params(canonical: speaksCanonicalProtocol)
        nextID += 1
        let id = nextID, owner = generation
        let frame = HermesJSON.object(["jsonrpc": .string("2.0"), "id": .number(Double(id)),
                                       "method": .string(call.method), "params": .object(params)])
        let text = String(decoding: try JSONEncoder().encode(frame), as: UTF8.self)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let deadline = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: self?.options.rpcDeadline ?? .seconds(30)) } catch { return }
                    guard let self, self.generation == owner, self.pending[id] != nil else { return }
                    self.end(HermesError.transport, state: .stale)
                }
                pending[id] = Pending(continuation: continuation, deadline: deadline, method: call.method)
                Task { @MainActor [weak self] in
                    guard let self, self.generation == owner, self.pending[id] != nil else { return }
                    do { try await socket.send(.string(text)) }
                    catch { self.fail(error, generation: owner) }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.generation == owner, self.pending[id] != nil else { return }
                // A cancelled write may already have reached the server. Do not retry it.
                self.end(CancellationError(), state: .stale)
            }
        }
    }

    /// Reply to a server request (e.g. legacy clarify/approval requests).
    public func respond(to id: String, result: HermesJSON) async throws {
        guard let socket else { throw HermesError.stale }
        let frame = HermesJSON.object(["jsonrpc": .string("2.0"), "id": .string(id), "result": result])
        let text = String(decoding: try JSONEncoder().encode(frame), as: UTF8.self)
        let owner = generation
        do { try await socket.send(.string(text)) }
        catch { fail(error, generation: owner); throw HermesError.transport }
    }

    @discardableResult public func observeEvents(_ observer: @escaping @MainActor (HermesJSON) -> Void) -> UUID {
        let id = UUID(); observers[id] = observer; return id
    }
    public func removeObserver(_ id: UUID) { observers[id] = nil; disconnectObservers[id] = nil }
    @discardableResult func observeDisconnect(_ observer: @escaping @MainActor (Error) -> Void) -> UUID {
        let id = UUID(); disconnectObservers[id] = observer; return id
    }

    func retainSubscription(profile: String, sessionID: String, subscriptionID: String, holder: UUID) {
        let key = SubscriptionKey(profile: profile, sessionID: sessionID)
        var entry = subscriptions[key] ?? Subscription(id: subscriptionID, holders: [])
        entry.id = subscriptionID
        entry.holders.insert(holder)
        subscriptions[key] = entry
    }

    func beginAttachment(holder: UUID) { attaching.insert(holder) }
    func finishAttachment(holder: UUID, socketGeneration: Int) {
        guard generation == socketGeneration else { return }
        attaching.remove(holder)
        detachUnusedSubscriptions()
    }

    func releaseSubscriptions(holder: UUID) {
        for key in Array(subscriptions.keys) {
            guard var entry = subscriptions[key], entry.holders.remove(holder) != nil else { continue }
            subscriptions[key] = entry
        }
        detachUnusedSubscriptions()
    }

    private func detachUnusedSubscriptions() {
        // A pending resume can return an existing subscription, even under a different
        // runtime id. Wait until all such replies arrive before detaching an orphan.
        guard attaching.isEmpty else { return }
        for key in Array(subscriptions.keys) {
            guard let entry = subscriptions[key], entry.holders.isEmpty else { continue }
            subscriptions[key] = nil
            if state == .connected {
                let subscriptionID = entry.id, owner = generation
                Task { @MainActor [weak self] in
                    guard let self, self.generation == owner else { return }
                    _ = try? await self.call(.sessionDetach(profile: key.profile, sessionID: key.sessionID,
                                                           subscriptionID: subscriptionID))
                }
            }
        }
    }

    public func close() { end(nil, state: .closed) }

    private func startReader(_ socket: any HermesSocket, generation owner: Int) {
        reader = Task { @MainActor [weak self] in
            do {
                while !Task.isCancelled {
                    let frame = try await Self.receive(socket)
                    guard let self, self.generation == owner else { return }
                    self.lastFrame = self.options.now()
                    self.consume(frame)
                }
            } catch { self?.fail(error, generation: owner) }
        }
    }

    private static func receive(_ socket: any HermesSocket) async throws -> HermesJSON {
        let message = try await socket.receive()
        let data: Data
        switch message {
        case .string(let text): data = Data(text.utf8)
        case .data(let bytes): data = bytes
        @unknown default: throw HermesError.unsupported
        }
        return try JSONDecoder().decode(HermesJSON.self, from: data)
    }

    private func startHeartbeat(generation owner: Int) {
        guard options.automaticHeartbeat else { return }
        let interval = options.heartbeatInterval
        heartbeat = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self, self.generation == owner else { return }
                self.heartbeatTick(at: self.options.now())
            }
        }
    }

    // Kept synchronous so silence still closes a socket whose send is stuck.
    func heartbeatTick(at now: ContinuousClock.Instant) {
        guard let socket else { return }
        if lastFrame.duration(to: now) >= options.silenceInterval {
            end(HermesError.transport, state: .stale)
            return
        }
        // The server must send gateway.ready and receive capabilities first.
        guard state == .connected else { return }
        beat += 1
        let text = #"{"jsonrpc":"2.0","id":"heartbeat-\#(beat)","method":"gateway.ping","params":{}}"#
        let owner = generation
        Task { @MainActor [weak self] in
            do { try await socket.send(.string(text)) } catch { self?.fail(error, generation: owner) }
        }
    }

    private func consume(_ frame: HermesJSON) {
        if frame["method"].text == "event" {
            for observer in Array(observers.values) { observer(frame["params"]) }
            return
        }
        if frame["id"].text != nil, frame["method"].text != nil {
            for observer in Array(observers.values) { observer(frame) }
            return
        }
        guard let id = frame["id"].integer, let entry = pending.removeValue(forKey: id) else { return }
        entry.deadline.cancel()
        if let code = frame["error"]["code"].integer {
            let data = frame["error"]["data"]
            let reason: HermesFenceRefusal.Reason?
            switch data["reason"].text {
            case "stale_generation": reason = .generation
            case "revision_conflict": reason = .revision
            default: reason = nil
            }
            if speaksCanonicalProtocol, let reason {
                entry.continuation.resume(throwing: HermesFenceRefusal(reason: reason, revision: data["revision"].integer,
                                                                        generation: data["execution_generation"].integer))
            } else if entry.method.hasPrefix("plugin."), let pluginReason = data["reason"].text, !pluginReason.isEmpty {
                // Plugin RPC refusals (e.g. session:control denied) keep Hermes' reason for the caller.
                entry.continuation.resume(throwing: HermesPluginRefusal(code: code, reason: pluginReason))
            } else { entry.continuation.resume(throwing: HermesError.rejected(code)) }
        } else if frame["result"] != .null { entry.continuation.resume(returning: frame["result"]) }
        else { entry.continuation.resume(throwing: HermesError.unsupported) }
    }

    private func fail(_ error: Error, generation owner: Int) {
        guard owner == generation else { return }
        end(error, state: .stale)
    }

    private func end(_ error: Error?, state newState: State) {
        let wasLive = socket != nil || opening != nil
        generation += 1
        opening?.cancel(); opening = nil
        reader?.cancel(); reader = nil
        heartbeat?.cancel(); heartbeat = nil
        if let socket { Task { await socket.cancel() } }
        socket = nil
        state = newState
        subscriptions.removeAll()
        attaching.removeAll()
        let interrupted = pending.values
        pending.removeAll()
        for entry in interrupted { entry.deadline.cancel(); entry.continuation.resume(throwing: error ?? HermesError.stale) }
        if wasLive {
            for observer in Array(disconnectObservers.values) { observer(error ?? HermesError.stale) }
        }
    }
}
