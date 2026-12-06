import Foundation
import NemoHermes
import Observation

/// A window-scoped remote session. Closing it retires the entire connection;
/// it never owns or changes Nemo's local chat history.
@MainActor @Observable
final class HermesSessionController {
    enum State: Equatable { case closed, connecting, connected, reconnecting, failed }

    private(set) var state: State = .closed
    private(set) var sessions: [HermesJSON] = []
    private(set) var snapshot: HermesJSON?
    /// The server's history response is retained separately from the live replay.
    private(set) var history: HermesJSON?
    private(set) var historyError: Error?
    private(set) var serverRequests: [HermesJSON] = []
    private(set) var lastError: Error?
    private(set) var reducer: HermesTurnReducer?
    var items: [HermesTranscriptEvent] { reducer?.items ?? [] }
    var usage: HermesUsage? { reducer?.usage }

    private let settings: HermesServerSettings
    @ObservationIgnored private let connectionFactory: () throws -> HermesConnection
    @ObservationIgnored private var connection: HermesConnection?
    @ObservationIgnored private var connectionConfiguration: HermesServerSettings.Configuration?
    @ObservationIgnored private var session: HermesSession?
    @ObservationIgnored private var sessionGateway: HermesGateway?
    @ObservationIgnored private var settingsObserver: UUID?
    private var generation = 0

    init(settings: HermesServerSettings = .shared, connectionFactory: (() throws -> HermesConnection)? = nil) {
        self.settings = settings
        self.connectionFactory = connectionFactory ?? { try settings.makeConnection() }
    }

    func listSessions() async throws {
        observeSettings()
        let owner = generation
        let connection = try await connected(owner: owner)
        let gateway = connection.gateway()
        try await gateway.connect()
        try check(owner)
        // session.list in HermesCall is the special hidden Bot Chat lookup.
        // The Dashboard's general session picker is paged through REST instead.
        let profile = settings.configuration.defaultProfile
        var rows: [HermesJSON] = []
        while true {
            let data = try await connection.data(.sessionList(profile: profile, offset: rows.count))
            try check(owner)
            let result = try JSONDecoder().decode(HermesJSON.self, from: data)
            guard let page = result["sessions"].list else { throw HermesError.unsupported }
            rows.append(contentsOf: page)
            if page.count < 100 { break }
        }
        sessions = rows
        state = .connected
    }

    func openSession(key: String) async throws {
        guard !key.isEmpty else { throw HermesError.invalidAddress }
        observeSettings()
        generation += 1
        let owner = generation
        session?.close()
        session = nil; sessionGateway = nil
        reducer = nil; snapshot = nil; history = nil; historyError = nil; serverRequests = []; lastError = nil
        state = .connecting
        do {
            let connection = try await connected(owner: owner)
            let profile = settings.configuration.defaultProfile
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
                self.lastError = nil
                self.state = .connected
            }
            let recovery = try await current.reconnect()
            try check(owner)
            guard session === current else { throw HermesError.stale }
            apply(recovery, session: current)
            state = .connected

            // History and live events stay separate: a snapshot may overlap the replay.
            do {
                let data = try await connection.data(.sessionMessages(key: key, profile: profile, offset: 0))
                try check(owner)
                history = try JSONDecoder().decode(HermesJSON.self, from: data)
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
        return try await session.call(.promptSubmit(sessionID: runtime, text: text, fence: session.fence))
    }

    @discardableResult func stop() async throws -> HermesJSON {
        let (session, runtime) = try activeSession()
        return try await session.call(.sessionInterrupt(sessionID: runtime, fence: session.fence))
    }

    @discardableResult func steer(_ text: String) async throws -> HermesJSON {
        let (session, runtime) = try activeSession()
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
        if let settingsObserver { settings.removeObserver(settingsObserver); self.settingsObserver = nil }
        session?.close(); session = nil; sessionGateway = nil
        connection?.retire(); connection = nil; connectionConfiguration = nil
        sessions = []; snapshot = nil; history = nil; historyError = nil; serverRequests = []; reducer = nil; lastError = nil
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
        if recovery.reset || reducer?.sessionID != runtime { reducer = HermesTurnReducer(sessionID: runtime) }
        snapshot = recovery.snapshot
        for event in recovery.replayedEvents + recovery.bufferedEvents { reducer?.apply(event) }
        if recovery.reset { reducer?.restoreInFlight(from: recovery.snapshot) }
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
