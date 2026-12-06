import Foundation
import NemoHermes
import Observation

private enum HermesSessionActionError: LocalizedError {
    case busy
    var errorDescription: String? { "This session is still replying. Stop it before deleting it." }
}

/// A window-scoped remote session. Closing it retires the entire connection;
/// it never owns or changes Nemo's local chat history.
@MainActor @Observable
final class HermesSessionController {
    enum State: Equatable { case closed, connecting, connected, reconnecting, failed }

    private(set) var state: State = .closed
    private(set) var sessions: [HermesJSON] = []
    private(set) var projects: HermesJSON = .null
    private(set) var snapshot: HermesJSON?
    /// The server's history response is retained separately from the live replay.
    private(set) var history: HermesJSON?
    private(set) var historyError: Error?
    private(set) var serverRequests: [HermesJSON] = []
    private(set) var lastError: Error?
    private(set) var reducer: HermesTurnReducer?
    private(set) var initialInFlightUserID: String?
    var items: [HermesTranscriptEvent] { reducer?.items ?? [] }
    var displayItems: [HermesTranscriptEvent] {
        guard let rows = history?["messages"].list else { return items }
        let rowIDs = Set(rows.compactMap { $0["id"].integer ?? $0["row_id"].integer })
        let represented = initialReplayTurns.filter { $0.rowIDs.isSubset(of: rowIDs) }
            .reduce(into: Set<String>()) { $0.formUnion($1.eventIDs) }
        return items.filter { !represented.contains($0.id) }
    }
    var usage: HermesUsage? { reducer?.usage }

    private let settings: HermesServerSettings
    @ObservationIgnored private let connectionFactory: () throws -> HermesConnection
    @ObservationIgnored private var connection: HermesConnection?
    @ObservationIgnored private var connectionConfiguration: HermesServerSettings.Configuration?
    @ObservationIgnored private var session: HermesSession?
    @ObservationIgnored private var sessionGateway: HermesGateway?
    @ObservationIgnored private var settingsObserver: UUID?
    private var generation = 0
    private var initialReplayTurns: [HermesTurnReducer.PersistedTurn] = []
    @ObservationIgnored private var listObservers: [ObjectIdentifier: (gateway: HermesGateway, id: UUID)] = [:]
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    private var refreshAgain = false

    init(settings: HermesServerSettings = .shared, connectionFactory: (() throws -> HermesConnection)? = nil) {
        self.settings = settings
        self.connectionFactory = connectionFactory ?? { try settings.makeConnection() }
    }

    func listSessions() async throws {
        observeSettings()
        let owner = generation
        let connection = try await connected(owner: owner)
        let profile = settings.configuration.defaultProfile
        let gateway = connection.gateway(profile: connection.servesWebapp ? profile : nil)
        observeList(gateway)
        try await gateway.connect()
        try check(owner)
        // session.list is the special hidden Bot Chat lookup; general sessions use REST.
        var profiles = [profile]
        do {
            let reply = try await gateway.call(.profilesList)
            for entry in reply["profiles"].list ?? [] {
                if let name = entry["name"].text, !name.isEmpty, !profiles.contains(name) { profiles.append(name) }
            }
        } catch {
            try check(owner)
            guard gateway.state == .connected else { throw error }
        }
        var rows: [HermesJSON] = []
        var projectRows: [HermesJSON] = []
        for profile in profiles {
            let profileGateway = connection.gateway(profile: connection.servesWebapp ? profile : nil)
            observeList(profileGateway)
            try await profileGateway.connect()
            try check(owner)
            var offset = 0
            while true {
                let data = try await connection.data(.sessionList(profile: profile, offset: offset))
                try check(owner)
                let result = try JSONDecoder().decode(HermesJSON.self, from: data)
                guard let page = result["sessions"].list else { throw HermesError.unsupported }
                rows.append(contentsOf: page.map { Self.tagProfile($0, profile: profile) })
                offset += page.count
                if page.count < 100 { break }
            }
            // Projects are optional on older gateways; workspace still groups those sessions.
            do {
                let tree = try await profileGateway.call(.projectsTree(profile: profile))
                projectRows.append(contentsOf: (tree["projects"].list ?? []).map { Self.tagProfile($0, profile: profile) })
            } catch {
                try check(owner)
                guard profileGateway.state == .connected else { throw error }
            }
            try check(owner)
        }
        sessions = rows
        projects = .object(["projects": .array(projectRows)])
        if session == nil { state = .connected; lastError = nil }
    }

    var defaultProfile: String { settings.configuration.defaultProfile }

    func refreshSessions() {
        if refreshTask != nil { refreshAgain = true; return }
        let owner = generation
        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            repeat {
                self.refreshAgain = false
                do { try await self.listSessions() }
                catch { if self.generation == owner { self.lastError = error } }
            } while self.refreshAgain && self.generation == owner && !Task.isCancelled
            if self.generation == owner { self.refreshTask = nil }
        }
    }

    private func observeList(_ gateway: HermesGateway) {
        let key = ObjectIdentifier(gateway)
        guard listObservers[key] == nil else { return }
        let id = gateway.observeEvents { [weak self] frame in
            if frame["type"].text == "sessions.changed" { self?.refreshSessions() }
        }
        listObservers[key] = (gateway, id)
    }

    private static func tagProfile(_ row: HermesJSON, profile: String) -> HermesJSON {
        guard var fields = row.fields else { return row }
        fields["_nemo_profile"] = .string(profile)
        return .object(fields)
    }

    private func removeListObservers() {
        for observer in listObservers.values { observer.gateway.removeObserver(observer.id) }
        listObservers.removeAll()
    }

    func newSession() async throws -> String {
        observeSettings()
        let owner = generation
        let connection = try await connected(owner: owner)
        let profile = settings.configuration.defaultProfile
        let gateway = connection.gateway(profile: connection.servesWebapp ? profile : nil)
        observeList(gateway)
        try await gateway.connect()
        try check(owner)
        let reply = try await gateway.call(.sessionNew(profile: profile))
        try check(owner)
        guard let key = reply["stored_session_id"].text ?? reply["session_key"].text, !key.isEmpty else {
            throw HermesError.unsupported
        }
        return key
    }

    func changeSession(key: String, profile: String, title: String?) async throws {
        let owner = generation
        let connection = try await connected(owner: owner)
        let gateway = connection.gateway(profile: connection.servesWebapp ? profile : nil)
        let temporary = HermesSession(gateway: gateway, profile: profile, storedKey: key, automaticReconnect: false)
        defer { temporary.close() }
        let recovery = try await temporary.reconnect()
        try check(owner)
        guard let runtime = temporary.runtimeID else { throw HermesError.stale }
        if gateway.speaksCanonicalProtocol {
            guard let revision = temporary.revision else { throw HermesError.unsupported }
            let reply = try await temporary.call(.sessionMutate(profile: profile, runtime: runtime, revision: revision,
                                                                generation: temporary.executionGeneration, title: title))
            guard reply["operation"].text == (title == nil ? "delete" : "rename") else { throw HermesError.unsupported }
        } else if let title {
            _ = try await temporary.call(.sessionRename(runtime: runtime, title: title))
        } else {
            let running = recovery.snapshot["running"].flag ?? recovery.snapshot["info"]["running"].flag
            let selected = session?.storedKey == key && session?.profile == profile
            guard running != true, !(selected && reducer?.isRunning == true) else {
                throw HermesSessionActionError.busy
            }
            // Legacy deletion requires closing this client's resumed runtime first.
            _ = try await temporary.call(.sessionClose(runtime: runtime))
            temporary.close()
            if selected {
                session?.close(); session = nil; sessionGateway = nil
                state = .failed
            }
            _ = try await gateway.call(.sessionDelete(profile: profile, key: key))
        }
        try check(owner)
    }

    func openSession(key: String, profile requestedProfile: String? = nil) async throws {
        guard !key.isEmpty else { throw HermesError.invalidAddress }
        observeSettings()
        generation += 1
        // Let an in-flight read finish; cancelling a gateway RPC retires its socket.
        refreshTask = nil; refreshAgain = false
        let owner = generation
        session?.close()
        session = nil; sessionGateway = nil
        reducer = nil; snapshot = nil; history = nil; historyError = nil; serverRequests = []; lastError = nil
        initialReplayTurns = []
        initialInFlightUserID = nil
        state = .connecting
        do {
            let connection = try await connected(owner: owner)
            let profile = requestedProfile ?? settings.configuration.defaultProfile
            let gateway = connection.gateway(profile: connection.servesWebapp ? profile : nil)
            let current = HermesSession(gateway: gateway, profile: profile, storedKey: key)
            session = current; sessionGateway = gateway
            current.onEvent = { [weak self, weak current] frame in
                guard let self, let current, self.session === current else { return }
                if frame["id"].text != nil, frame["method"].text != nil {
                    if !self.serverRequests.contains(where: { $0["id"].text == frame["id"].text }) {
                        self.serverRequests.append(frame)
                    }
                } else {
                    if frame["type"].text == "request.cancel", let id = frame["payload"]["id"].text {
                        self.serverRequests.removeAll { $0["id"].text == id }
                    }
                    self.reducer?.apply(frame)
                }
            }
            current.onError = { [weak self, weak current] error in
                guard let self, let current, self.session === current else { return }
                self.lastError = error
                if let failure = error as? HermesError {
                    switch failure {
                    case .replayRequiresSnapshot, .wrongIdentity, .differentHost, .outdated,
                         .signInChanged, .browserSignInRequired, .unsupported, .gatewayListener,
                         .rejected(401), .rejected(403), .stale:
                        self.state = .failed
                    default: self.state = .reconnecting
                    }
                } else { self.state = .reconnecting }
            }
            current.onRecovery = { [weak self, weak current] recovery in
                guard let self, let current, self.session === current else { return }
                self.apply(recovery, session: current)
                if recovery.reset { self.adoptReplayBoundary(recovery) }
                self.lastError = nil
                self.state = .connected
            }
            let recovery = try await current.reconnect()
            try check(owner)
            guard session === current else { throw HermesError.stale }
            apply(recovery, session: current)
            adoptReplayBoundary(recovery)
            state = .connected

            // History and live events stay separate: a snapshot may overlap the replay.
            do {
                var rows: [HermesJSON] = []
                while true {
                    let data = try await connection.data(.sessionMessages(key: key, profile: profile, offset: rows.count))
                    try check(owner)
                    let page = try JSONDecoder().decode(HermesJSON.self, from: data)
                    guard let messages = page["messages"].list else { throw HermesError.unsupported }
                    rows.insert(contentsOf: messages, at: 0)
                    if messages.count < 100 { history = .object(["messages": .array(rows)]); break }
                }
            } catch {
                try check(owner)
                historyError = error
            }
        } catch {
            if generation == owner {
                lastError = error
                if session?.isConnected != true { state = .failed }
            }
            throw error
        }
    }

    @discardableResult func send(_ text: String) async throws -> HermesJSON {
        let (session, runtime) = try activeSession()
        // Record before dispatch: an error can mean the server received the prompt.
        reducer?.appendUser(text)
        reducer?.markSubmitted()
        do { return try await session.call(.promptSubmit(sessionID: runtime, text: text, fence: session.fence)) }
        catch {
            if self.session === session, error is HermesFenceRefusal || (error as? HermesError).map({
                if case .rejected = $0 { return true }; return false
            }) == true { reducer?.rejectSubmission() }
            throw error
        }
    }

    @discardableResult func stop() async throws -> HermesJSON {
        let (session, runtime) = try activeSession()
        return try await session.call(.sessionInterrupt(sessionID: runtime, fence: session.fence))
    }

    @discardableResult func steer(_ text: String) async throws -> HermesJSON {
        let (session, runtime) = try activeSession()
        reducer?.appendUser(text)
        return try await session.call(.sessionSteer(sessionID: runtime, text: text, fence: session.fence))
    }

    @discardableResult func answerApproval(id: String, choice: HermesCall.ApprovalChoice) async throws -> HermesJSON {
        let (session, runtime) = try activeSession()
        guard let gateway = sessionGateway else { throw HermesError.stale }
        let fence: HermesCall.Fence?
        if gateway.speaksCanonicalProtocol {
            guard let request = request(id: id, approval: true), !request.settled,
                  let generation = request.generation else { throw HermesError.stale }
            fence = .init(profile: session.profile, generation: generation)
        } else {
            guard request(id: id, approval: true).map({ !$0.settled }) == true || hasServerRequest(id) else {
                throw HermesError.stale
            }
            fence = nil
        }
        let reply = try await session.call(.approvalRespond(sessionID: runtime, requestID: id, choice: choice, fence: fence))
        if self.session === session, !gateway.speaksCanonicalProtocol, reply["resolved"].integer != nil {
            serverRequests.removeAll { $0["id"].text == id }
        }
        return reply
    }

    @discardableResult func answerClarification(id: String, answer: String) async throws -> HermesJSON {
        let (session, runtime) = try activeSession()
        guard let gateway = sessionGateway else { throw HermesError.stale }
        if gateway.speaksCanonicalProtocol {
            guard let request = request(id: id, approval: false), !request.settled,
                  let generation = request.generation else { throw HermesError.stale }
            return try await session.call(.clarifyRespond(sessionID: runtime, promptID: id, answer: answer,
                                                          fence: .init(profile: session.profile, generation: generation)))
        }
        guard request(id: id, approval: false).map({ !$0.settled }) == true || hasServerRequest(id) else {
            throw HermesError.stale
        }
        let reply = try await session.call(.requestAnswer(id: id, result: .answer(answer)))
        if self.session === session, ["ok", "expired"].contains(reply["status"].text ?? "") {
            serverRequests.removeAll { $0["id"].text == id }
        }
        return reply
    }

    /// Legacy server requests have their own string ID, not a canonical prompt ID.
    func answerServerRequest(id: String, result: HermesCall.RequestAnswer, questionID: String? = nil) async throws {
        let (session, _) = try activeSession()
        guard let gateway = sessionGateway, hasServerRequest(id) else {
            throw HermesError.stale
        }
        if let questionID, case .answer(let answer) = result {
            _ = try await session.call(.clarifyLock(requestID: id, questionID: questionID, answer: answer))
        } else if gateway.speaksCanonicalProtocol {
            try await gateway.respond(to: id, result: result.json)
        } else {
            _ = try await session.call(.requestAnswer(id: id, result: result))
        }
    }

    func close() {
        generation += 1
        refreshTask?.cancel(); refreshTask = nil; refreshAgain = false
        removeListObservers()
        if let settingsObserver { settings.removeObserver(settingsObserver); self.settingsObserver = nil }
        session?.close(); session = nil; sessionGateway = nil
        connection?.retire(); connection = nil; connectionConfiguration = nil
        sessions = []; projects = .null; snapshot = nil; history = nil; historyError = nil; serverRequests = []; reducer = nil; lastError = nil
        initialReplayTurns = []
        initialInFlightUserID = nil
        state = .closed
    }

    private func connected(owner: Int) async throws -> HermesConnection {
        try check(owner)
        if let connection, connectionConfiguration == settings.configuration {
            try await connection.signIn()
            try check(owner)
            return connection
        }
        session?.close(); session = nil; sessionGateway = nil
        removeListObservers()
        connection?.retire()
        let connection = try connectionFactory()
        self.connection = connection
        connectionConfiguration = settings.configuration
        try await connection.signIn()
        try check(owner)
        return connection
    }

    private func apply(_ recovery: HermesSession.Recovery, session: HermesSession) {
        guard let runtime = session.runtimeID else { return }
        if recovery.reset || reducer?.sessionID != runtime {
            let key = recovery.snapshot["stored_session_id"].text ?? recovery.snapshot["session_key"].text ?? session.storedKey
            reducer = HermesTurnReducer(sessionID: runtime, storedSessionID: key)
        }
        snapshot = recovery.snapshot
        for event in recovery.replayedEvents + recovery.bufferedEvents { reducer?.apply(event) }
        if recovery.reset { reducer?.restoreInFlight(from: recovery.snapshot) }
    }

    private func adoptReplayBoundary(_ recovery: HermesSession.Recovery) {
        initialReplayTurns = reducer?.persistedTurns ?? []
        initialInFlightUserID = nil
        if let text = recovery.snapshot["inflight"]["user"].text, !text.isEmpty {
            initialInFlightUserID = items.last { $0.kind == .user(text) }?.id
        }
    }

    private func activeSession() throws -> (HermesSession, String) {
        guard connectionConfiguration == settings.configuration, let session, session.isConnected,
              let runtime = session.runtimeID else { throw HermesError.stale }
        return (session, runtime)
    }

    private func request(id: String, approval: Bool) -> HermesTranscriptEvent.Request? {
        items.reversed().compactMap { item in
            switch item.kind {
            case .approval(let request) where approval && request.id == id: return request
            case .clarify(let request) where !approval && request.id == id: return request
            default: return nil
            }
        }.first
    }

    private func hasServerRequest(_ id: String) -> Bool {
        serverRequests.contains { $0["id"].text == id }
    }

    private func check(_ owner: Int) throws {
        guard owner == generation, !Task.isCancelled else { throw HermesError.stale }
    }

    private func observeSettings() {
        guard settingsObserver == nil else { return }
        settingsObserver = settings.observeChanges { [weak self] in self?.close() }
    }
}
