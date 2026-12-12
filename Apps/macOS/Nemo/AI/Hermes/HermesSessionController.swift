import Foundation
import NemoCore
import NemoHermes
import Observation

private enum HermesSessionActionError: LocalizedError {
    case busy
    var errorDescription: String? { "This session is still replying. Stop it before deleting it." }
}

struct HermesModelOption: Identifiable, Equatable {
    let id: String
    let provider: String
    let allowsReasoning: Bool
    let canDisableReasoning: Bool
    var identity: String { provider + "\u{1f}" + id }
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
    private(set) var modelOptions: [HermesModelOption] = []
    private(set) var suggestions: [HermesSuggestion] = []
    @ObservationIgnored var onTurnChange: (@MainActor () -> Void)?
    var items: [HermesTranscriptEvent] { reducer?.items ?? [] }
    var displayItems: [HermesTranscriptEvent] {
        guard let rows = history?["messages"].list else { return items }
        let rowIDs = Set(rows.compactMap { $0["id"].integer ?? $0["row_id"].integer })
        let represented = initialReplayTurns.filter { $0.rowIDs.isSubset(of: rowIDs) }
            .reduce(into: Set<String>()) { $0.formUnion($1.eventIDs) }
        return items.filter {
            switch $0.kind {
            case .approval, .clarify: return true
            default: return !represented.contains($0.id)
            }
        }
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
    private var modelOptionsRevision = 0
    private var catalogRevision = 0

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
                stopRemote(); session?.close(); session = nil; sessionGateway = nil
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
        stopRemote(); session?.close()
        session = nil; sessionGateway = nil
        reducer = nil; snapshot = nil; history = nil; historyError = nil; serverRequests = []; modelOptions = []; lastError = nil
        suggestions = []; catalogRevision += 1
        modelOptionsRevision += 1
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
                    let method = frame["method"].text
                    if method == "approval" || method == "clarify" {
                        let params = frame["params"]
                        let id = method == "approval" ? (params["request_id"].text ?? frame["id"].text) : frame["id"].text
                        if let id { self.reducer?.addRequest(id: id, approval: method == "approval", payload: params,
                                                             generation: params["execution_generation"].integer) }
                    }
                } else {
                    self.applyEvent(frame)
                }
                self.onTurnChange?()
            }
            current.onError = { [weak self, weak current] error in
                guard let self, let current, self.session === current else { return }
                self.lastError = error
                self.suggestions = []; self.catalogRevision += 1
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
                self.syncRemote()
                self.restorePending(session: current)
                self.refreshModelOptions(session: current)
                self.refreshCatalog(session: current)
                self.onTurnChange?()
            }
            let recovery = try await current.reconnect()
            try check(owner)
            guard session === current else { throw HermesError.stale }
            apply(recovery, session: current)
            adoptReplayBoundary(recovery)
            state = .connected
            syncRemote()
            await loadPending(session: current)
            try check(owner)
            refreshModelOptions(session: current)
            refreshCatalog(session: current)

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

    @discardableResult func send(_ text: String, images: [HermesCall.Image] = []) async throws -> HermesJSON {
        let (session, runtime) = try activeSession()
        // Record before dispatch: an error can mean the server received the prompt.
        reducer?.appendUser(text)
        reducer?.markSubmitted()
        do { return try await session.call(.promptSubmit(sessionID: runtime, text: text, fence: session.fence, images: images)) }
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
        if gateway.speaksCanonicalProtocol, let request = request(id: id, approval: true), let generation = request.generation {
            guard !request.settled else { throw HermesError.stale }
            fence = .init(profile: session.profile, generation: generation)
        } else {
            guard request(id: id, approval: true).map({ !$0.settled }) == true || hasServerRequest(id) else {
                throw HermesError.stale
            }
            fence = nil
        }
        let reply = try await session.call(.approvalRespond(sessionID: runtime, requestID: id, choice: choice, fence: fence))
        if self.session === session {
            let status = reply["status"].text
            if status == "resolved" || (fence == nil && (reply["resolved"].integer ?? 0) > 0) {
                reducer?.settleRequest(id: id, approval: true, outcome: choice.rawValue)
            } else if status == "already_resolved" || (fence == nil && reply["resolved"].integer == 0) {
                reducer?.settleRequest(id: id, approval: true)
            }
            if status == "resolved" || status == "already_resolved" || reply["resolved"].integer != nil {
                serverRequests.removeAll { $0["id"].text == id || $0["params"]["request_id"].text == id }
            } else {
                throw HermesError.unsupported
            }
        }
        return reply
    }

    @discardableResult func answerClarification(id: String, answer: String) async throws -> HermesJSON {
        let (session, runtime) = try activeSession()
        guard let gateway = sessionGateway else { throw HermesError.stale }
        if gateway.speaksCanonicalProtocol, let request = request(id: id, approval: false), let generation = request.generation {
            guard !request.settled else { throw HermesError.stale }
            let reply = try await session.call(.clarifyRespond(sessionID: runtime, promptID: id, answer: answer,
                                                              fence: .init(profile: session.profile, generation: generation)))
            if self.session === session, ["resolved", "already_resolved"].contains(reply["status"].text ?? "") {
                reducer?.settleRequest(id: id, approval: false, outcome: reply["status"].text == "resolved" ? answer : nil)
            } else if self.session === session {
                throw HermesError.unsupported
            }
            return reply
        }
        guard request(id: id, approval: false).map({ !$0.settled }) == true || hasServerRequest(id) else {
            throw HermesError.stale
        }
        if gateway.speaksCanonicalProtocol {
            guard hasServerRequest(id) else { throw HermesError.stale }
            try await gateway.respond(to: id, result: HermesCall.RequestAnswer.answer(answer).json)
            guard self.session === session else { throw HermesError.stale }
            serverRequests.removeAll { $0["id"].text == id }
            reducer?.settleRequest(id: id, approval: false, outcome: answer)
            return .object(["status": .string("ok")])
        }
        let reply = try await session.call(.requestAnswer(id: id, result: .answer(answer)))
        if self.session === session, ["ok", "expired"].contains(reply["status"].text ?? "") {
            serverRequests.removeAll { $0["id"].text == id }
            reducer?.settleRequest(id: id, approval: false, outcome: reply["status"].text == "ok" ? answer : nil)
        } else if self.session === session {
            throw HermesError.unsupported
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

    func answerQuestions(id: String, answers: [(id: String, answer: String)]) async throws {
        let (session, _) = try activeSession()
        guard hasServerRequest(id), !answers.isEmpty else { throw HermesError.stale }
        for answer in answers {
            let reply = try await session.call(.clarifyLock(requestID: id, questionID: answer.id, answer: answer.answer))
            guard self.session === session else { throw HermesError.stale }
            if reply["status"].text == "expired" {
                reducer?.settleRequest(id: id, approval: false)
                serverRequests.removeAll { $0["id"].text == id }
                return
            } else if reply["status"].text == "ok", let remaining = reply["remaining"].list {
                if remaining.isEmpty {
                    reducer?.settleRequest(id: id, approval: false, outcome: answers.map(\.answer).joined(separator: "; "))
                    serverRequests.removeAll { $0["id"].text == id }
                    return
                }
            } else { throw HermesError.unsupported }
        }
    }

    func setReasoning(_ effort: String) async throws {
        let (session, runtime) = try activeSession()
        let reply = try await session.call(.configReasoning(sessionID: runtime, profile: session.profile, effort: effort))
        guard self.session === session, reply["key"].text == "reasoning", reply["value"].text == effort else { throw HermesError.unsupported }
        reducer?.setReasoningEffort(effort)
    }

    func setModel(_ option: HermesModelOption, confirmation: String? = nil, legacyConfirmed: Bool = false) async throws -> HermesJSON {
        let (session, runtime) = try activeSession()
        guard modelOptions.contains(option), let gateway = sessionGateway else { throw HermesError.stale }
        let reply: HermesJSON
        if gateway.speaksCanonicalProtocol {
            guard let revision = session.revision else { throw HermesError.stale }
            reply = try await session.call(.mutateModel(profile: session.profile, runtime: runtime, revision: revision,
                generation: session.executionGeneration, model: option.id, provider: option.provider, confirm: confirmation))
            guard reply["operation"].text == "model" || reply["status"].text == "confirmation_required" else { throw HermesError.unsupported }
            if reply["status"].text == "confirmation_required" {
                guard let token = reply["confirm"].text, !token.isEmpty else { throw HermesError.unsupported }
            }
        } else {
            func safe(_ value: String) -> Bool {
                !value.isEmpty && !value.contains(where: { $0.isWhitespace }) && !value.contains("--") && !value.contains(where: { "‒–—―".contains($0) })
            }
            guard safe(option.id), safe(option.provider) else { throw HermesError.unsupported }
            let value = "\(option.id) --provider \(option.provider) --session"
            reply = try await session.call(.configModel(sessionID: runtime, profile: session.profile, value: value, confirm: legacyConfirmed))
            guard reply["key"].text == "model", reply["scope"].text == "session", reply["value"].text != nil,
                  reply["confirm_required"].flag != nil else { throw HermesError.unsupported }
        }
        guard self.session === session else { throw HermesError.stale }
        if gateway.speaksCanonicalProtocol { session.adoptMutation(reply) }
        if reply["status"].text != "confirmation_required", reply["confirm_required"].flag != true { refreshModelOptions(session: session) }
        return reply
    }

    /// Uploads use the authenticated Dashboard image endpoint and file.attach RPC used by Hermex.
    func upload(data: Data, name: String, mime: String, image: Bool) async throws -> (reference: String?, image: HermesCall.Image?) {
        let (session, runtime) = try activeSession()
        guard let connection else { throw HermesError.stale }
        let dataURL = "data:\(mime);base64," + data.base64EncodedString()
        let reply: HermesJSON
        if image {
            let bytes = try await connection.data(.uploadImage(profile: session.profile, filename: name, dataURL: dataURL))
            reply = try JSONDecoder().decode(HermesJSON.self, from: bytes)
        } else {
            reply = try await session.call(.fileAttach(sessionID: runtime, name: UUID().uuidString + "-" + name, dataURL: dataURL))
        }
        guard self.session === session, session.isConnected else { throw HermesError.stale }
        guard let path = reply["path"].text, (path.hasPrefix("/") || path.wholeMatch(of: /[A-Za-z]:[\\\/].*/) != nil),
              !path.contains("\n"), !path.contains("\r"), !path.contains("\0") else { throw HermesError.unsupported }
        if image {
            guard reply["ok"].flag == true else { throw HermesError.unsupported }
            let uploaded = HermesCall.Image(path: path, mime: reply["mime_type"].text ?? mime)
            if sessionGateway?.speaksCanonicalProtocol == true { return (nil, uploaded) }
            let filename = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
            return ("[The user attached an image: \(filename)]\n[Examine it with the vision_analyze tool using image_url: \(path)]", nil)
        }
        guard reply["attached"].flag == true, let reference = reply["ref_text"].text,
              reference.hasPrefix("@file:"), !reference.contains("\n"), !reference.contains("\r") else { throw HermesError.unsupported }
        return (reference, nil)
    }

    func close() {
        generation += 1
        refreshTask?.cancel(); refreshTask = nil; refreshAgain = false
        removeListObservers()
        if let settingsObserver { settings.removeObserver(settingsObserver); self.settingsObserver = nil }
        stopRemote(); session?.close(); session = nil; sessionGateway = nil
        connection?.retire(); connection = nil; connectionConfiguration = nil
        sessions = []; projects = .null; snapshot = nil; history = nil; historyError = nil; serverRequests = []; reducer = nil; modelOptions = []; suggestions = []; lastError = nil
        modelOptionsRevision += 1
        catalogRevision += 1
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
        stopRemote(); session?.close(); session = nil; sessionGateway = nil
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
        for event in recovery.replayedEvents { applyEvent(event) }
        reducer?.restoreInFlight(from: recovery.snapshot)
        restoreSnapshotRequests(recovery.snapshot, runtime: runtime)
        for event in recovery.bufferedEvents { applyEvent(event) }
        restoreServerRequests()
    }

    private func applyEvent(_ frame: HermesJSON) {
        if frame["type"].text == "request.cancel", let id = frame["payload"]["id"].text {
            let approvalID = serverRequests.first { $0["id"].text == id }?["params"]["request_id"].text ?? id
            serverRequests.removeAll { $0["id"].text == id }
            reducer?.settleRequest(id: approvalID, approval: true)
            reducer?.settleRequest(id: id, approval: false)
        }
        if ["approval.settled", "clarify.settled"].contains(frame["type"].text ?? ""),
           let id = frame["payload"]["prompt_id"].text {
            serverRequests.removeAll { $0["id"].text == id || $0["params"]["request_id"].text == id }
        }
        reducer?.apply(frame)
    }

    private func restoreSnapshotRequests(_ snapshot: HermesJSON, runtime: String) {
        for prompt in snapshot["prompts"].list ?? [] {
            guard let id = prompt["prompt_id"].text, let kind = prompt["kind"].text,
                  ["approval", "clarify"].contains(kind), let generation = prompt["execution_generation"].integer else { continue }
            reducer?.addRequest(id: id, approval: kind == "approval", payload: prompt, generation: generation)
        }
        for frame in snapshot["open_requests"].list ?? [] {
            let method = frame["method"].text, params = frame["params"]
            guard (method == "approval" || method == "clarify"), params["session_id"].text == runtime,
                  let envelopeID = frame["id"].text else { continue }
            let id = method == "approval" ? (params["request_id"].text ?? envelopeID) : envelopeID
            reducer?.addRequest(id: id, approval: method == "approval", payload: params,
                                generation: params["execution_generation"].integer)
            if request(id: id, approval: method == "approval").map({ !$0.settled }) == true,
               !serverRequests.contains(where: { $0["id"].text == envelopeID }) { serverRequests.append(frame) }
        }
    }

    private func restoreServerRequests() {
        for frame in serverRequests {
            let method = frame["method"].text, params = frame["params"]
            guard method == "approval" || method == "clarify" else { continue }
            let id = method == "approval" ? (params["request_id"].text ?? frame["id"].text) : frame["id"].text
            if let id { reducer?.addRequest(id: id, approval: method == "approval", payload: params,
                                            generation: params["execution_generation"].integer) }
        }
    }

    private func restorePending(session: HermesSession) {
        Task { @MainActor [weak self, weak session] in
            guard let self, let session else { return }
            await self.loadPending(session: session)
            self.onTurnChange?()
        }
    }

    private func refreshModelOptions(session: HermesSession) {
        modelOptionsRevision += 1
        let revision = modelOptionsRevision
        Task { @MainActor [weak self, weak session] in
            guard let self, let session, let runtime = session.runtimeID else { return }
            do {
                let reply = try await session.call(.modelOptions(sessionID: runtime, profile: session.profile))
                guard self.session === session, session.runtimeID == runtime, self.modelOptionsRevision == revision,
                      let providers = reply["providers"].list else { return }
                var options: [HermesModelOption] = [], seen: Set<String> = []
                for provider in providers {
                    guard let slug = provider["slug"].text, !slug.isEmpty, provider["authenticated"].flag != false else { continue }
                    let unavailable = Set((provider["unavailable_models"].list ?? []).compactMap(\.text))
                    for model in (provider["models"].list ?? []).compactMap(\.text) where !model.isEmpty && !unavailable.contains(model) {
                        let option = HermesModelOption(id: model, provider: slug,
                            allowsReasoning: provider["capabilities"][model]["reasoning"].flag != false,
                            canDisableReasoning: provider["capabilities"][model]["can_disable_reasoning"].flag != false)
                        if seen.insert(option.identity).inserted { options.append(option) }
                    }
                }
                self.modelOptions = options
                if let model = reply["model"].text { self.reducer?.setModel(model, provider: reply["provider"].text) }
            } catch { /* Optional on older servers. */ }
        }
    }

    private func refreshCatalog(session: HermesSession) {
        catalogRevision += 1
        let revision = catalogRevision
        suggestions = []
        Task { @MainActor [weak self, weak session] in
            guard let self, let session, let runtime = session.runtimeID, let connection = self.connection else { return }
            do {
                let catalog = try await session.call(.commandsCatalog(sessionID: runtime))
                let skillsData = try? await connection.data(.skills(profile: session.profile))
                let skills = skillsData.flatMap { try? JSONDecoder().decode(HermesJSON.self, from: $0) } ?? .array([])
                guard self.session === session, session.isConnected, session.runtimeID == runtime,
                      self.catalogRevision == revision else { return }
                self.suggestions = HermesSuggestion.catalog(catalog, skills: skills)
            } catch { /* Optional on older servers. */ }
        }
    }

    var dashboardURL: URL? { URL(string: settings.configuration.dashboardURL) }

    func skillContent(_ name: String) async throws -> String {
        let (session, _) = try activeSession()
        guard let connection else { throw HermesError.stale }
        let body = try await connection.data(.skillContent(name: name, profile: session.profile))
        guard self.session === session, session.isConnected else { throw HermesError.stale }
        let json = try JSONDecoder().decode(HermesJSON.self, from: body)
        guard let content = json["content"].text else { throw HermesError.unsupported }
        return content
    }

    /// The write route has no profile argument. Confirm the Dashboard's active profile first.
    private func memoryConnection() async throws -> HermesConnection {
        let (session, _) = try activeSession()
        guard let connection else { throw HermesError.stale }
        let body = try await connection.data(.profilesActive)
        let json = try JSONDecoder().decode(HermesJSON.self, from: body)
        guard self.session === session, session.isConnected else { throw HermesError.stale }
        guard json["current"].text == session.profile else { throw HermesError.unsupported }
        return connection
    }

    func loadMemory() async throws -> HermesServerMemory {
        let owner = generation
        let connection = try await memoryConnection()
        let body = try await connection.data(.memory)
        try check(owner)
        guard self.connection === connection else { throw HermesError.stale }
        return try HermesServerMemory(JSONDecoder().decode(HermesJSON.self, from: body))
    }

    func saveMemory(section: HermesMemorySection, content: String, memory: HermesServerMemory) async throws {
        guard memory.permits(content, section: section) else { throw HermesMemoryLimitError() }
        let owner = generation
        let connection = try await memoryConnection()
        let body = try await connection.data(.memoryWrite(section: section, content: content))
        try check(owner)
        guard self.connection === connection else { throw HermesError.stale }
        let reply = try JSONDecoder().decode(HermesJSON.self, from: body)
        guard reply["ok"].flag != false else { throw HermesError.unsupported }
    }

    private func loadPending(session: HermesSession) async {
        guard let runtime = session.runtimeID else { return }
        let generation = session.executionGeneration
        do {
            let reply = try await session.call(.approvalPending(sessionID: runtime))
            guard self.session === session, session.runtimeID == runtime, session.executionGeneration == generation else { return }
            reducer?.restorePendingApprovals(reply, generation: sessionGateway?.speaksCanonicalProtocol == true ? generation : nil)
        } catch {
            // Older servers may not implement this optional read; replay remains authoritative.
        }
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

    // MARK: Remote read-only capabilities: per-server opt-in (default OFF), advertised only while this Chat session is connected.
    static let remoteDeviceKey = "hermes.remoteCapabilities.deviceID"
    @ObservationIgnored private var remoteBridge: HermesRemoteCapabilityBridge?
    @ObservationIgnored private let remoteHost = RemoteCapabilityHost(executor: CalendarRemoteExecutor())
    @ObservationIgnored private let remoteConsent = RemoteCapabilityConsent()
    private(set) var remoteStatus: RemoteCapabilityStatus = .off
    /// Bumped on consent changes so SwiftUI re-reads `remoteCapabilitiesEnabled`.
    private var remoteConsentRevision = 0

    /// Consent for the CURRENTLY configured server only; a different host/install starts off.
    private var remoteServerKey: String? {
        RemoteCapabilityConsent.serverKey(url: settings.configuration.dashboardURL, installID: settings.configuration.expectedInstallID)
    }
    var remoteCapabilitiesAvailable: Bool { remoteServerKey != nil }
    var remoteCapabilitiesEnabled: Bool {
        get { _ = remoteConsentRevision; return remoteConsent.isEnabled(for: remoteServerKey) }
        set { remoteConsent.set(newValue, for: remoteServerKey); remoteConsentRevision += 1; syncRemote() }
    }

    /// (Re)registers with a fresh registration id (never replays), or withdraws when off/not connected.
    /// Registration outcome is surfaced in `remoteStatus` (never swallowed).
    private func syncRemote() {
        stopRemote()
        let enabled = remoteCapabilitiesEnabled
        remoteHost.isEnabled = enabled
        guard enabled else { remoteStatus = .off; return }
        guard state == .connected, let gateway = sessionGateway, let runtime = session?.runtimeID else {
            remoteStatus = .waitingForConnection; return
        }
        let bridge = HermesRemoteCapabilityBridge(gateway: gateway, sessionID: runtime,
                                                  deviceID: Self.remoteDeviceID(), host: remoteHost)
        remoteBridge = bridge
        remoteStatus = .registering
        bridge.onStateChange = { [weak self, weak bridge] state in
            guard let self, let bridge, self.remoteBridge === bridge else { return }
            switch state {
            case .registered: self.remoteStatus = .ready
            case .registering: self.remoteStatus = .registering
            case .failed(let code): self.remoteStatus = .failed(code)
            case .idle: break
            }
        }
        Task { @MainActor [weak self] in
            do { try await bridge.start() } catch {
                guard let self, self.remoteBridge === bridge else { return }
                if case .failed = self.remoteStatus {} else {
                    self.remoteStatus = .failed((error as? RemoteFailure)?.code ?? "transport")
                }
            }
        }
    }

    private func stopRemote() { remoteBridge?.onStateChange = nil; remoteBridge?.stop(); remoteBridge = nil; remoteHost.cancelAll() }

    /// Random, non-identifying id for this Mac's Nemo install (not a hardware id, not a secret).
    private static func remoteDeviceID() -> String {
        if let id = UserDefaults.standard.string(forKey: remoteDeviceKey), id.count == 32 { return id }
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        UserDefaults.standard.set(id, forKey: remoteDeviceKey)
        return id
    }

    private func check(_ owner: Int) throws {
        guard owner == generation, !Task.isCancelled else { throw HermesError.stale }
    }

    private func observeSettings() {
        guard settingsObserver == nil else { return }
        settingsObserver = settings.observeChanges { [weak self] in self?.close() }
    }
}
