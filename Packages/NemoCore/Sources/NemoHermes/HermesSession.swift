import Foundation

/// A session's identity, cursor and fencing state, independent of any UI.
/// Reconnection replays reads only; it never resends a command or prompt.
@MainActor public final class HermesSession {
    public struct Recovery: Sendable {
        public let snapshot: HermesJSON
        public let replayedEvents: [HermesJSON]
        /// Live events held during recovery, after deduplication against the replay.
        public let bufferedEvents: [HermesJSON]
        public let reset: Bool
    }

    public let profile: String
    public let storedKey: String
    public private(set) var runtimeID: String?
    public private(set) var replayEpoch: String?
    public private(set) var sequence = 0
    public private(set) var executionGeneration: Int?
    public private(set) var revision: Int?
    public private(set) var isConnected = false
    public var onEvent: (@MainActor (HermesJSON) -> Void)?
    public var onError: (@MainActor (Error) -> Void)?
    public var onRecovery: (@MainActor (Recovery) -> Void)?

    private let gateway: HermesGateway
    private let automaticReconnect: Bool
    private let holder = UUID()
    private var eventObserver: UUID?
    private var disconnectObserver: UUID?
    private var recoveryTask: Task<Void, Never>?
    var hasReconnectTask: Bool { recoveryTask != nil }
    private var recovering = false
    private var held: [HermesJSON] = []
    private var overflow = false
    private var closed = false
    private var generation = 0

    public init(gateway: HermesGateway, profile: String, storedKey: String, automaticReconnect: Bool = true) {
        self.gateway = gateway
        self.profile = profile
        self.storedKey = storedKey
        self.automaticReconnect = automaticReconnect
        eventObserver = gateway.observeEvents { [weak self] in self?.receive($0) }
        disconnectObserver = gateway.observeDisconnect { [weak self] in self?.disconnected($0) }
    }

    /// Performs Hermex's resume → events.since → resume sequence.
    @discardableResult public func reconnect() async throws -> Recovery {
        guard !closed, !recovering else { throw HermesError.stale }
        recovering = true
        isConnected = false
        held = []; overflow = false
        let owner = generation
        defer { recovering = false }
        try await gateway.connect()
        try check(owner)
        let first = try await resume(owner)
        guard let runtime = first["session_id"].text, !runtime.isEmpty else { throw HermesError.wrongIdentity }
        let identity = first["stored_session_id"].text ?? first["session_key"].text
        guard identity?.isEmpty == false else { throw HermesError.wrongIdentity }
        let epoch = gateway.speaksCanonicalProtocol ? first["replay_epoch"].text : gateway.replayEpoch
        guard let epoch, !epoch.isEmpty else { throw HermesError.wrongIdentity }
        let reset = replayEpoch != epoch || runtimeID != runtime
        if reset { sequence = 0; executionGeneration = nil; revision = nil }
        runtimeID = runtime; replayEpoch = epoch
        adoptFences(first)
        let replay = try await gateway.call(.sessionEventsSince(profile: profile, sessionID: runtime,
                                                               lastSeen: sequence, replayEpoch: epoch))
        try check(owner)
        let (missed, latest) = try reconcile(replay, runtime: runtime, epoch: epoch)
        let snapshot = try await resume(owner)
        guard snapshot["session_id"].text == runtime else { throw HermesError.wrongIdentity }
        if overflow { throw HermesError.replayRequiresSnapshot }
        var cursor = latest
        var buffered: [HermesJSON] = []
        for frame in held where frame["session_id"].text == runtime {
            guard let next = frame["seq"].integer, next > 0 else { throw HermesError.replayRequiresSnapshot }
            if next <= cursor { continue }
            guard next == cursor + 1 else { throw HermesError.replayRequiresSnapshot }
            cursor = next
            buffered.append(frame)
        }
        held = []
        sequence = cursor
        for frame in missed { adoptFences(frame) }
        adoptFences(snapshot)
        for frame in buffered { adoptFences(frame) }
        isConnected = true
        return Recovery(snapshot: snapshot, replayedEvents: missed, bufferedEvents: buffered, reset: reset)
    }

    /// Sends a command only on the current socket; callers must decide how to handle an uncertain outcome.
    public func call(_ call: HermesCall) async throws -> HermesJSON {
        guard isConnected else { throw HermesError.stale }
        return try await gateway.call(call)
    }

    public var fence: HermesCall.Fence { .init(profile: profile, generation: executionGeneration) }

    /// A mutation reply can advance fences before the corresponding event arrives.
    public func adoptMutation(_ reply: HermesJSON) {
        guard isConnected, reply["session_id"].text == runtimeID else { return }
        if let value = reply["revision"].integer, value >= (revision ?? 0) { revision = value }
        if let value = reply["execution_generation"].integer, value >= (executionGeneration ?? 0) { executionGeneration = value }
    }

    public func close() {
        guard !closed else { return }
        closed = true; generation += 1; isConnected = false
        recoveryTask?.cancel(); recoveryTask = nil
        if let eventObserver { gateway.removeObserver(eventObserver) }
        if let disconnectObserver { gateway.removeObserver(disconnectObserver) }
        gateway.releaseSubscriptions(holder: holder)
    }

    private func check(_ owner: Int) throws {
        guard !closed, generation == owner, !Task.isCancelled else { throw HermesError.stale }
    }

    private func retain(_ snapshot: HermesJSON, runtime: String) {
        if let id = snapshot["subscription_id"].text, !id.isEmpty {
            gateway.retainSubscription(profile: profile, sessionID: runtime, subscriptionID: id, holder: holder)
        }
    }

    private func resume(_ owner: Int) async throws -> HermesJSON {
        let socketOwner = gateway.socketGeneration
        gateway.beginAttachment(holder: holder)
        defer { gateway.finishAttachment(holder: holder, socketGeneration: socketOwner) }
        let snapshot = try await gateway.call(.sessionResume(profile: profile, sessionID: storedKey))
        do { try check(owner) } catch {
            releaseLate(snapshot, socketGeneration: socketOwner)
            throw error
        }
        if let runtime = snapshot["session_id"].text { retain(snapshot, runtime: runtime) }
        return snapshot
    }

    private func releaseLate(_ snapshot: HermesJSON, socketGeneration: Int) {
        guard gateway.socketGeneration == socketGeneration, let runtime = snapshot["session_id"].text,
              let id = snapshot["subscription_id"].text, !id.isEmpty else { return }
        gateway.retainSubscription(profile: profile, sessionID: runtime, subscriptionID: id, holder: holder)
        gateway.releaseSubscriptions(holder: holder)
    }

    private func reconcile(_ reply: HermesJSON, runtime: String, epoch: String) throws -> ([HermesJSON], Int) {
        guard let latest = reply["latest_seq"].integer, latest >= 0,
              let receivedEpoch = reply["epoch"].text, !receivedEpoch.isEmpty,
              let truncated = reply["truncated"].flag, let events = reply["events"].list else { throw HermesError.unsupported }
        guard receivedEpoch == epoch, !truncated, reply["snapshot_required"].flag != true, latest >= sequence
        else { throw HermesError.replayRequiresSnapshot }
        var cursor = sequence
        var result: [HermesJSON] = []
        for event in events {
            guard event["session_id"].text == runtime else { throw HermesError.wrongIdentity }
            guard let next = event["seq"].integer, next > 0, next <= latest else { throw HermesError.unsupported }
            if next <= cursor { continue }
            guard next == cursor + 1 else { throw HermesError.replayRequiresSnapshot }
            cursor = next
            result.append(event)
        }
        guard cursor == latest else { throw HermesError.replayRequiresSnapshot }
        return (result, latest)
    }

    private func adoptFences(_ value: HermesJSON) {
        if let number = value["revision"].integer ?? value["payload"]["revision"].integer { revision = number }
        if let number = value["execution_generation"].integer ?? value["payload"]["execution_generation"].integer {
            executionGeneration = number
        }
    }

    private func receive(_ frame: HermesJSON) {
        if frame["type"].text == "session.reclaimed" {
            let payload = frame["payload"]
            let matchesRuntime = runtimeID.map { payload["session_id"].text == $0 } ?? false
            if matchesRuntime || payload["stored_session_id"].text == storedKey {
                disconnected(HermesError.transport)
            }
            return
        }
        // Server requests use a string id and must not be delayed behind snapshot recovery.
        if frame["id"].text != nil, frame["method"].text != nil {
            if let runtimeID, frame["params"]["session_id"].text == runtimeID { onEvent?(frame) }
            return
        }
        if recovering {
            if held.count < 512 { held.append(frame) } else { overflow = true }
        } else if isConnected, frame["session_id"].text == runtimeID {
            do { try consumeLive(frame) }
            catch { isConnected = false; onError?(error) }
        }
    }

    private func consumeLive(_ frame: HermesJSON) throws {
        guard let next = frame["seq"].integer, next > 0 else { throw HermesError.replayRequiresSnapshot }
        if next <= sequence { return }
        guard next == sequence + 1 else { throw HermesError.replayRequiresSnapshot }
        sequence = next
        adoptFences(frame)
        onEvent?(frame)
    }

    private func disconnected(_ error: Error) {
        guard !closed else { return }
        generation += 1
        isConnected = false
        onError?(error)
        if let failure = error as? HermesError, failure == .stale { return }
        guard automaticReconnect, recoveryTask == nil else { return }
        recoveryTask = Task { @MainActor [weak self] in
            var delay = 1
            while let self, !self.closed, !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(delay)) } catch { break }
                do {
                    let result = try await self.reconnect()
                    self.onRecovery?(result)
                    break
                } catch {
                    self.onError?(error)
                    // A replay fence or authentication failure needs caller intervention.
                    if let failure = error as? HermesError {
                        switch failure {
                        case .replayRequiresSnapshot, .wrongIdentity, .differentHost, .outdated,
                             .signInChanged, .browserSignInRequired, .unsupported, .gatewayListener:
                            self.recoveryTask = nil; return
                        case .rejected(let code) where code == 401 || code == 403:
                            self.recoveryTask = nil; return
                        default: break
                        }
                    }
                    delay = min(delay * 2, 30)
                }
            }
            self?.recoveryTask = nil
        }
    }
}
