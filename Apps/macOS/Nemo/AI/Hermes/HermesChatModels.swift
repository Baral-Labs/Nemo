import Foundation
import NemoHermes
import Observation

/// Window ownership is independent of the local ChatStore and can be tested without a window.
@MainActor @Observable
final class HermesChatMode {
    enum Mode: String, CaseIterable { case local = "Local", hermes = "Hermes" }
    private(set) var mode: Mode = .local
    @ObservationIgnored private let closeRemote: @MainActor () -> Void

    init(closeRemote: @escaping @MainActor () -> Void) { self.closeRemote = closeRemote }
    func select(_ mode: Mode) {
        guard self.mode != mode else { return }
        if mode == .local { closeRemote() }
        self.mode = mode
    }
    func close() { closeRemote(); mode = .local }
}

@MainActor @Observable
final class HermesChatCoordinator {
    let remote: HermesSessionController
    var selectedID: String?
    var selectedKey: String?
    var selectedProfile: String?
    var search = ""
    var draft = ""
    var error: String?
    var busy = false
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    private var selectionGeneration = 0

    init(remote: HermesSessionController = HermesSessionController()) { self.remote = remote }

    func close() {
        selectionGeneration += 1
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        remote.close()
        selectedID = nil; selectedKey = nil; selectedProfile = nil; search = ""; draft = ""; error = nil; busy = false
    }

    func refresh() { remote.refreshSessions() }

    func select(_ id: String?) {
        guard let id, id != selectedID || remote.state != .connected else { return }
        let rows = HermesSidebarModel.groups(rows: remote.sessions, projects: remote.projects,
                                              defaultProfile: remote.defaultProfile, search: "").flatMap(\.sessions)
        let fallback: HermesSidebarSession? = {
            guard id == selectedID, let key = selectedKey, let profile = selectedProfile else { return nil }
            return HermesSidebarSession(row: .object(["id": .string(key), "_nemo_profile": .string(profile)]),
                                        defaultProfile: remote.defaultProfile, owners: [:])
        }()
        guard let row = rows.first(where: { $0.id == id }) ?? fallback else { return }
        selectionGeneration += 1
        let owner = selectionGeneration
        selectedID = id; selectedKey = row.key; selectedProfile = row.profile; draft = ""; busy = true
        perform {
            defer { if self.selectionGeneration == owner { self.busy = false } }
            guard self.selectionGeneration == owner else { throw HermesError.stale }
            try await self.remote.openSession(key: row.key, profile: row.profile)
        }
    }

    func newSession() {
        guard !busy else { return }
        selectionGeneration += 1
        let owner = selectionGeneration
        busy = true
        perform {
            defer { if self.selectionGeneration == owner { self.busy = false } }
            let key = try await self.remote.newSession()
            guard self.selectionGeneration == owner else { throw HermesError.stale }
            let profile = self.remote.defaultProfile
            self.selectedID = HermesSidebarSession.identity(profile: profile, key: key)
            self.selectedKey = key; self.selectedProfile = profile; self.draft = ""
            try await self.remote.openSession(key: key)
            self.remote.refreshSessions()
        }
    }

    func rename(_ row: HermesSidebarSession, title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        perform {
            try await self.remote.changeSession(key: row.key, profile: row.profile, title: title)
            self.remote.refreshSessions()
        }
    }

    func delete(_ row: HermesSidebarSession) {
        perform {
            try await self.remote.changeSession(key: row.key, profile: row.profile, title: nil)
            if self.selectedID == row.id {
                self.selectedID = nil; self.selectedKey = nil; self.selectedProfile = nil
                // Retire the now-deleted subscription before fetching the updated list.
                self.remote.close()
            }
            self.remote.refreshSessions()
        }
    }

    func send(steer: Bool = false) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, selectedID != nil, remote.state == .connected else { return }
        draft = ""
        let owner = selectionGeneration
        perform {
            guard self.selectionGeneration == owner else { throw HermesError.stale }
            if steer { _ = try await self.remote.steer(text) }
            else { _ = try await self.remote.send(text) }
        }
    }

    func stop() {
        let owner = selectionGeneration
        perform {
            guard self.selectionGeneration == owner else { throw HermesError.stale }
            _ = try await self.remote.stop()
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        let id = UUID()
        error = nil
        tasks[id] = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { self.tasks[id] = nil }
            do { try await action() }
            catch {
                guard !Task.isCancelled, (error as? HermesError) != .stale else { return }
                self.error = HermesChatError.message(error)
            }
        }
    }
}

enum HermesChatError {
    static func message(_ error: Error) -> String {
        if error is HermesFenceRefusal { return "The session changed on the server. Try again." }
        guard let error = error as? HermesError else { return error.localizedDescription }
        switch error {
        case .invalidAddress: return "Check the Hermes Server address in Settings."
        case .invalidHeader: return "Check the Hermes Server headers in Settings."
        case .differentHost, .wrongIdentity: return "The server identity changed. Check Hermes Server settings."
        case .signInChanged, .browserSignInRequired: return "Sign in to the Hermes Server in Settings."
        case .outdated: return "Update the Hermes Server to use this session."
        case .rejected(let code): return "The server refused this request (\(code))."
        case .replayRequiresSnapshot: return "The session could not be restored. Select it again to reconnect."
        case .gatewayListener, .transport: return "Could not connect to the Hermes Server."
        case .unsupported: return "The server could not complete this request."
        case .stale: return "The session is no longer connected."
        }
    }
}

struct HermesSidebarSession: Identifiable, Equatable {
    let id: String
    let key: String
    let title: String
    let profile: String
    let workspace: String?
    let project: String?
    let projectID: String?
    let updated: Date?

    init?(row: HermesJSON, defaultProfile: String, owners: [String: (id: String, name: String)]) {
        guard let key = row["id"].text, !key.isEmpty else { return nil }
        self.key = key
        title = Self.nonempty(row["title"].text) ?? Self.nonempty(row["preview"].text) ?? "Untitled Session"
        profile = Self.nonempty(row["_nemo_profile"].text) ?? Self.nonempty(row["profile"].text) ?? defaultProfile
        id = Self.identity(profile: profile, key: key)
        workspace = Self.nonempty(row["cwd"].text) ?? Self.nonempty(row["workspace"].text)
            ?? Self.nonempty(row["workspace"]["path"].text)
        project = owners[id]?.name ?? Self.nonempty(row["project"].text) ?? Self.nonempty(row["project"]["label"].text)
            ?? Self.nonempty(row["project"]["name"].text)
        projectID = owners[id]?.id ?? Self.nonempty(row["project"]["id"].text)
        let value = row["last_active"] == .null ? row["started_at"] : row["last_active"]
        if case .number(let stamp) = value, stamp.isFinite, stamp > 0 { updated = Date(timeIntervalSince1970: stamp) }
        else { updated = nil }
    }

    static func identity(profile: String, key: String) -> String { "\(profile)\u{1f}\(key)" }

    private static func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

enum HermesSidebarModel {
    struct Group: Identifiable {
        let id: String
        let title: String
        let sessions: [HermesSidebarSession]
    }

    static func groups(rows: [HermesJSON], projects: HermesJSON, defaultProfile: String, search: String) -> [Group] {
        var owners: [String: (id: String, name: String)] = [:]
        for project in projects["projects"].list ?? [] {
            guard project["isNoProject"].flag != true,
                  let id = project["id"].text, id != "__no_project__" else { continue }
            let name = project["label"].text ?? id
            let profile = project["_nemo_profile"].text ?? defaultProfile
            for session in project["sessionIds"].list ?? [] {
                if let key = session.text {
                    let identity = HermesSidebarSession.identity(profile: profile, key: key)
                    if owners[identity] == nil { owners[identity] = (id, name) }
                }
            }
        }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let sessions = rows.compactMap { HermesSidebarSession(row: $0, defaultProfile: defaultProfile, owners: owners) }
            .filter { session in
                query.isEmpty || [session.title, session.profile, session.workspace ?? "", session.project ?? ""]
                    .contains { $0.localizedCaseInsensitiveContains(query) }
            }
        var buckets: [String: [HermesSidebarSession]] = [:]
        let showProfile = Set(sessions.map(\.profile)).count > 1
        for session in sessions {
            let key = session.projectID ?? session.project ?? session.workspace ?? session.profile
            buckets["\(session.profile)\u{1f}\(key)", default: []].append(session)
        }
        return buckets.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { key in
            let rows = buckets[key]!.sorted {
                if $0.updated != $1.updated { return ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            let first = rows[0]
            let name = first.project ?? first.workspace.map { URL(fileURLWithPath: $0).lastPathComponent } ?? first.profile
            return Group(id: key, title: showProfile && name != first.profile ? "\(first.profile) · \(name)" : name, sessions: rows)
        }
    }
}

enum HermesScrollPolicy {
    static let threshold: Double = 80
    static func nearBottom(distance: Double) -> Bool { distance <= threshold }
    /// Content growth must not itself revoke following; only the reader can do so.
    static func following(current: Bool, distance: Double, userScrolled: Bool) -> Bool {
        userScrolled ? nearBottom(distance: distance) : current
    }
}

/// Convert only displayable server history. Live events remain owned by the reducer.
enum HermesHistoryProjection {
    static func items(_ history: HermesJSON?, live: [HermesTranscriptEvent], snapshot: HermesJSON? = nil,
                      inFlightUserID: String? = nil) -> [HermesTranscriptEvent] {
        var result: [HermesTranscriptEvent] = []
        var calls: [String: (String?, HermesJSON)] = [:]
        var users: [(index: Int, text: String, timestamp: Double?)] = []
        for (index, row) in (history?["messages"].list ?? []).enumerated() {
            guard row["display_kind"].text != "hidden" else { continue }
            let id = "history-\(index)"
            let text = row["display_content"].text ?? row["content"].text ?? row["text"].text
                ?? (row["content"].list ?? []).compactMap { $0.text ?? $0["text"].text }.joined()
            switch row["role"].text {
            case "user":
                if !text.isEmpty {
                    let timestamp: Double?
                    if case .number(let number) = row["timestamp"], number.isFinite { timestamp = number } else { timestamp = nil }
                    users.append((result.count, text, timestamp))
                    result.append(.init(id: id, kind: .user(text)))
                }
            case "assistant":
                for call in row["tool_calls"].list ?? [] {
                    guard let key = call["id"].text ?? call["call_id"].text else { continue }
                    let raw = call["function"]["arguments"]
                    let args = raw.text.flatMap { try? JSONDecoder().decode(HermesJSON.self, from: Data($0.utf8)) } ?? raw
                    calls[key] = (call["function"]["name"].text ?? call["name"].text, args)
                }
                if let thought = row["display_reasoning"].text ?? row["reasoning"].text ?? row["reasoning_content"].text,
                   !thought.isEmpty { result.append(.init(id: id + "-thinking", kind: .reasoning(thought))) }
                if !text.isEmpty { result.append(.init(id: id, kind: .assistant(text, streaming: false))) }
            case "tool":
                let key = row["tool_call_id"].text
                let call = key.flatMap { calls[$0] }
                let state: HermesTranscriptEvent.Tool.State = row["is_error"].flag == true ? .failed
                    : row["is_error"].flag == false ? .succeeded : .completed
                let tool = HermesTranscriptEvent.Tool(toolID: key, name: call?.0 ?? row["tool_name"].text,
                                                     arguments: call?.1 ?? .null, output: row["content"], state: state)
                result.append(.init(id: id, kind: .tool(tool)))
            default: break
            }
        }
        // A resumed in-flight prompt can already be in history. Prefer its live representation.
        let start = snapshot?["inflight"]["started_at"] ?? .null
        let fallback = snapshot?["turn_started_at"] ?? snapshot?["info"]["turn_started_at"] ?? .null
        let stamp = start == .null ? fallback : start
        if let first = live.first, first.id == inFlightUserID, case .user(let text) = first.kind,
           case .number(let started) = stamp, started.isFinite,
           let user = users.last(where: { $0.text == text && ($0.timestamp ?? -.infinity) >= started }) {
            result.removeSubrange(user.index...)
        }
        return result + live
    }
}
