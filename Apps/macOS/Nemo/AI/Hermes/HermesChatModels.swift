import Foundation
import ImageIO
import NemoAI
import NemoHermes
import Observation
import UniformTypeIdentifiers

/// A server-provided command or enabled skill; never mixed with Nemo's local tools.
struct HermesSuggestion: Identifiable, Equatable {
    let name: String
    let description: String?
    let skillName: String?
    var id: String { name.lowercased() }

    static func catalog(_ reply: HermesJSON, skills: HermesJSON) -> [Self] {
        var result: [Self] = [], seen: Set<String> = []
        let canon = reply["canon"].fields ?? [:]
        for row in reply["pairs"].list ?? [] {
            guard let cells = row.list, let raw = cells.first?.text, raw.hasPrefix("/"),
                  let target = canon[raw]?.text, target.lowercased() == raw.lowercased() else { continue }
            let name = String(raw.dropFirst())
            guard valid(name), seen.insert(name.lowercased()).inserted else { continue }
            result.append(Self(name: name, description: cells.dropFirst().first?.text, skillName: nil))
        }
        for row in skills.list ?? [] where row["enabled"].flag != false {
            guard let raw = row["name"].text else { continue }
            let name = slug(raw)
            guard valid(name), seen.insert(name).inserted else { continue }
            result.append(Self(name: name, description: row["description"].text, skillName: raw))
        }
        return result
    }

    static func matching(_ draft: String, in items: [Self]) -> [Self] {
        guard draft.hasPrefix("/"), !draft.dropFirst().contains(where: \.isWhitespace) else { return [] }
        let query = draft.dropFirst().lowercased()
        if query.isEmpty { return Array(items.prefix(20)) }
        func score(_ item: Self) -> Int? {
            let name = item.name.lowercased(), label = item.skillName?.lowercased() ?? name
            func field(_ text: String, base: Int, fuzzy: Bool) -> Int? {
                if text == query { return base }
                if text.hasPrefix(query) { return base + 2 }
                if text.split(whereSeparator: { "-_/".contains($0) }).dropFirst().contains(where: { $0.hasPrefix(query) }) { return base + 4 }
                if text.contains(query) { return base + 6 }
                if fuzzy {
                    var iterator = text.makeIterator()
                    if query.allSatisfy({ char in
                        while let next = iterator.next() { if next == char { return true } }
                        return false
                    }) { return base + 100 }
                }
                return nil
            }
            return [field(name, base: 0, fuzzy: true), field(label, base: 1, fuzzy: true),
                    item.description.flatMap { field($0.lowercased(), base: 30, fuzzy: false) }].compactMap { $0 }.min()
        }
        var ranked: [(item: Self, score: Int)] = []
        for item in items {
            if let value = score(item) { ranked.append((item, value)) }
        }
        ranked.sort { left, right in
            if left.score != right.score { return left.score < right.score }
            return left.item.name.localizedCaseInsensitiveCompare(right.item.name) == .orderedAscending
        }
        return ranked.prefix(20).map { $0.item }
    }

    private static func valid(_ name: String) -> Bool {
        !name.isEmpty && !name.contains(where: \.isWhitespace)
    }

    private static func slug(_ name: String) -> String {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let words = lower.components(separatedBy: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "_"))).filter { !$0.isEmpty }.joined(separator: "-")
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        let filtered = String(String.UnicodeScalarView(words.unicodeScalars.filter { allowed.contains($0) }))
        return filtered.split(separator: "-").joined(separator: "-")
    }
}

struct HermesServerMemory: Equatable {
    var agent: String
    var user: String
    var agentLimit: Int?
    var userLimit: Int?

    init(_ json: HermesJSON) throws {
        guard let agent = json["memory"].text, let user = json["user"].text else { throw HermesError.unsupported }
        self.agent = agent; self.user = user
        agentLimit = json["memory_char_limit"].integer
        userLimit = json["user_char_limit"].integer
    }

    func permits(_ content: String, section: HermesMemorySection) -> Bool {
        let limit = section == .memory ? agentLimit : userLimit
        return limit.map { content.unicodeScalars.count <= $0 } ?? true
    }
}

struct HermesMemoryLimitError: LocalizedError {
    var errorDescription: String? { "This is over the server's character limit. Shorten it before saving." }
}

struct HermesDraftFile: Identifiable, Sendable {
    let id = UUID()
    let name: String
    let mime: String
    let data: Data
    let image: Bool

    static let maxFile = 25 * 1024 * 1024
    static let maxTotal = 50 * 1024 * 1024
    static let limitMessage = "Use up to 8 attachments, 25 MB each and 50 MB total."

    static func prepare(data: Data, filename: String) throws -> Self {
        guard !data.isEmpty, data.count <= maxFile else { throw FileError.limit }
        let name = URL(fileURLWithPath: filename).lastPathComponent
        let type = UTType(filenameExtension: URL(fileURLWithPath: name).pathExtension) ?? .data
        if type.conforms(to: .image), let source = CGImageSourceCreateWithData(data as CFData, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceThumbnailMaxPixelSize: 4096
           ] as CFDictionary) {
            let alpha = image.alphaInfo
            let transparent = alpha == .first || alpha == .last || alpha == .premultipliedFirst || alpha == .premultipliedLast || alpha == .alphaOnly
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, (transparent ? UTType.png : UTType.jpeg).identifier as CFString, 1, nil) else { throw FileError.unreadable }
            CGImageDestinationAddImage(destination, image, (transparent ? [:] : [kCGImageDestinationLossyCompressionQuality: 0.9]) as CFDictionary)
            guard CGImageDestinationFinalize(destination), output.length <= maxFile else { throw FileError.limit }
            let base = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
            return Self(name: base + (transparent ? ".png" : ".jpg"), mime: transparent ? "image/png" : "image/jpeg", data: output as Data, image: true)
        }
        if type.conforms(to: .image) { throw FileError.unreadable }
        return Self(name: name, mime: type.preferredMIMEType ?? "application/octet-stream", data: data, image: false)
    }

    enum FileError: LocalizedError {
        case limit, unreadable
        var errorDescription: String? { self == .limit ? HermesDraftFile.limitMessage : "Could not read this attachment. Choose it again." }
    }
}

struct HermesQueuedPrompt: Identifiable, Sendable {
    let id = UUID()
    let text: String
    let files: [HermesDraftFile]
}

struct HermesModelConfirmation {
    let option: HermesModelOption
    let message: String
    let token: String?
}

/// Local queues are keyed by the full profile/session identity, never sent speculatively.
struct HermesPromptQueues {
    private(set) var sessions: [String: [HermesQueuedPrompt]] = [:]
    func items(for session: String) -> [HermesQueuedPrompt] { sessions[session] ?? [] }
    mutating func append(_ item: HermesQueuedPrompt, session: String) { sessions[session, default: []].append(item) }
    mutating func prepend(_ item: HermesQueuedPrompt, session: String) { sessions[session, default: []].insert(item, at: 0) }
    mutating func remove(_ id: UUID, session: String) { sessions[session]?.removeAll { $0.id == id } }
    mutating func clear() { sessions.removeAll() }
}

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
    /// Retire the socket without changing the selected mode; the window decides whether to resume.
    func suspend() { if mode == .hermes { closeRemote() } }
}

@MainActor @Observable
final class HermesChatCoordinator {
    let remote: HermesSessionController
    var selectedID: String?
    var selectedKey: String?
    var selectedProfile: String?
    var search = ""
    var draft = ""
    var context: [AIAttachment] = []
    var files: [HermesDraftFile] = []
    var contextNotice: String?
    var gatheringContext = false
    var preparingFiles = false
    var readingFiles = 0
    private(set) var queues = HermesPromptQueues()
    private(set) var sending = false
    private(set) var answering: Set<String> = []
    private(set) var changingSettings = false
    var modelConfirmation: HermesModelConfirmation?
    private var deferredModel: HermesModelOption?
    private var handledConfirmation: String?
    @ObservationIgnored private var pendingImports: [(data: Data, name: String)] = []
    var error: String?
    var busy = false
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    private(set) var selectionGeneration = 0

    init(remote: HermesSessionController = HermesSessionController()) {
        self.remote = remote
        remote.onTurnChange = { [weak self] in self?.turnChanged() }
    }

    var queued: [HermesQueuedPrompt] { selectedID.map { queues.items(for: $0) } ?? [] }

    func close() {
        selectionGeneration += 1
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        remote.close()
        queues.clear(); context = []; files = []; pendingImports = []; contextNotice = nil; gatheringContext = false; preparingFiles = false; readingFiles = 0; sending = false; answering = []
        changingSettings = false; modelConfirmation = nil; deferredModel = nil; handledConfirmation = nil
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
        selectedID = id; selectedKey = row.key; selectedProfile = row.profile; draft = ""; context = []; files = []; busy = true; sending = false
        gatheringContext = false; preparingFiles = false; readingFiles = 0; contextNotice = nil; pendingImports = []; answering = []
        changingSettings = false; modelConfirmation = nil; deferredModel = nil; handledConfirmation = nil
        perform {
            defer { if self.selectionGeneration == owner { self.busy = false; self.drainQueue() } }
            guard self.selectionGeneration == owner else { throw HermesError.stale }
            try await self.remote.openSession(key: row.key, profile: row.profile)
        }
    }

    func newSession() {
        guard !busy else { return }
        selectionGeneration += 1
        let owner = selectionGeneration
        gatheringContext = false; preparingFiles = false; readingFiles = 0; pendingImports = []
        answering = []; changingSettings = false; modelConfirmation = nil; deferredModel = nil; handledConfirmation = nil
        busy = true
        perform {
            defer { if self.selectionGeneration == owner { self.busy = false } }
            let key = try await self.remote.newSession()
            guard self.selectionGeneration == owner else { throw HermesError.stale }
            let profile = self.remote.defaultProfile
            self.selectedID = HermesSidebarSession.identity(profile: profile, key: key)
            self.selectedKey = key; self.selectedProfile = profile; self.draft = ""; self.context = []; self.files = []; self.sending = false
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
        guard (!text.isEmpty || !context.isEmpty || !files.isEmpty), selectedID != nil, remote.state == .connected,
              !sending, !preparingFiles, readingFiles == 0, !gatheringContext, !steer || files.isEmpty else { return }
        let prompt = ChatMessage.user(text.isEmpty && context.isEmpty && !files.isEmpty ? "Describe the attached file." : text,
                                      attachments: context).textWithInlinedFiles
        let item = HermesQueuedPrompt(text: prompt, files: files)
        draft = ""
        context = []; files = []; contextNotice = nil
        let owner = selectionGeneration
        if steer {
            perform {
                guard self.selectionGeneration == owner else { throw HermesError.stale }
                _ = try await self.remote.steer(prompt)
            }
        } else {
            start(item, fromQueue: false)
        }
    }

    func queue() {
        guard let id = selectedID, remote.reducer?.isRunning == true, !sending, !preparingFiles, readingFiles == 0, !gatheringContext else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !context.isEmpty || !files.isEmpty else { return }
        let prompt = ChatMessage.user(text.isEmpty && context.isEmpty && !files.isEmpty ? "Describe the attached file." : text,
                                      attachments: context).textWithInlinedFiles
        queues.append(HermesQueuedPrompt(text: prompt, files: files), session: id)
        draft = ""; context = []; files = []; contextNotice = nil
    }

    func removeQueued(_ id: UUID) {
        guard let session = selectedID else { return }
        queues.remove(id, session: session)
        drainQueue()
    }

    func addContext(_ gather: @escaping @MainActor () async throws -> AIAttachment) {
        guard !gatheringContext else { return }
        gatheringContext = true; contextNotice = nil
        let owner = selectionGeneration
        perform {
            defer { if self.selectionGeneration == owner { self.gatheringContext = false } }
            do {
                let result = try await gather()
                guard self.selectionGeneration == owner else { return }
                self.context.append(result)
            } catch is CancellationError { } catch {
                if self.selectionGeneration == owner { self.contextNotice = error.localizedDescription }
            }
        }
    }

    func addFiles(_ incoming: [(data: Data, name: String)]) {
        guard !incoming.isEmpty else { return }
        if preparingFiles { pendingImports.append(contentsOf: incoming); return }
        guard files.count + incoming.count <= 8, incoming.allSatisfy({ $0.data.count <= HermesDraftFile.maxFile }),
              files.reduce(incoming.reduce(0, { $0 + $1.data.count }), { $0 + $1.data.count }) <= HermesDraftFile.maxTotal else {
            contextNotice = HermesDraftFile.limitMessage; return
        }
        preparingFiles = true; contextNotice = nil
        let owner = selectionGeneration
        perform {
            defer {
                if self.selectionGeneration == owner {
                    self.preparingFiles = false
                    let pending = self.pendingImports
                    self.pendingImports = []
                    if !pending.isEmpty { self.addFiles(pending) }
                }
            }
            do {
                let prepared = try await Task.detached { try incoming.map { try HermesDraftFile.prepare(data: $0.data, filename: $0.name) } }.value
                guard self.selectionGeneration == owner else { return }
                guard self.files.reduce(prepared.reduce(0, { $0 + $1.data.count }), { $0 + $1.data.count }) <= HermesDraftFile.maxTotal else { throw HermesDraftFile.FileError.limit }
                self.files.append(contentsOf: prepared)
            } catch {
                if self.selectionGeneration == owner { self.contextNotice = error.localizedDescription }
            }
        }
    }

    private func drainQueue() {
        guard let id = selectedID, !busy, !sending, remote.state == .connected, remote.reducer?.isRunning == false,
              let item = queues.items(for: id).first else { return }
        start(item, fromQueue: true)
    }

    private func start(_ item: HermesQueuedPrompt, fromQueue: Bool) {
        guard let sessionID = selectedID, !sending else { return }
        let owner = selectionGeneration
        sending = true
        perform {
            var dispatched = false
            var completed = false
            defer {
                if self.selectionGeneration == owner {
                    self.sending = false
                    if completed { self.drainQueue() }
                }
            }
            do {
                var references: [String] = [], images: [HermesCall.Image] = []
                for file in item.files {
                    guard self.selectionGeneration == owner else { throw HermesError.stale }
                    let uploaded = try await self.remote.upload(data: file.data, name: file.name, mime: file.mime, image: file.image)
                    if let reference = uploaded.reference { references.append(reference) }
                    if let image = uploaded.image { images.append(image) }
                }
                guard self.selectionGeneration == owner, self.selectedID == sessionID else { throw HermesError.stale }
                if fromQueue {
                    guard self.queues.items(for: sessionID).contains(where: { $0.id == item.id }) else { return }
                    self.queues.remove(item.id, session: sessionID)
                }
                dispatched = true
                _ = try await self.remote.send(([item.text] + references).filter { !$0.isEmpty }.joined(separator: "\n\n"), images: images)
                completed = true
            } catch {
                let definitelyRejected = error is HermesFenceRefusal || (error as? HermesError).map {
                    if case .rejected = $0 { return true }; return false
                } == true
                if dispatched, fromQueue, definitelyRejected, self.selectionGeneration == owner {
                    self.queues.prepend(item, session: sessionID)
                }
                if !dispatched, !fromQueue, self.selectionGeneration == owner {
                    self.draft = [item.text, self.draft].filter { !$0.isEmpty }.joined(separator: "\n\n")
                    self.files = item.files + self.files
                }
                throw error
            }
        }
    }

    func stop() {
        let owner = selectionGeneration
        perform {
            guard self.selectionGeneration == owner else { throw HermesError.stale }
            _ = try await self.remote.stop()
        }
    }

    func answerApproval(_ id: String, choice: HermesCall.ApprovalChoice) {
        respond(id) { _ = try await self.remote.answerApproval(id: id, choice: choice) }
    }

    func setReasoning(_ value: String) {
        guard !changingSettings else { return }
        changingSettings = true
        let owner = selectionGeneration
        perform {
            defer { if self.selectionGeneration == owner { self.changingSettings = false } }
            try await self.remote.setReasoning(value)
        }
    }

    func setModel(_ option: HermesModelOption, confirmation: HermesModelConfirmation? = nil) {
        guard !changingSettings else { return }
        changingSettings = true; modelConfirmation = nil
        let owner = selectionGeneration
        perform {
            defer { if self.selectionGeneration == owner { self.changingSettings = false } }
            let reply = try await self.remote.setModel(option, confirmation: confirmation?.token, legacyConfirmed: confirmation != nil)
            guard self.selectionGeneration == owner else { throw HermesError.stale }
            if reply["status"].text == "confirmation_required" || reply["confirm_required"].flag == true {
                self.modelConfirmation = HermesModelConfirmation(option: option,
                    message: reply["confirm_message"].text ?? reply["warning"].text ?? "Confirm this model change?",
                    token: reply["confirm"].text)
            } else if reply["status"].text == "deferred" || reply["deferred"].flag == true {
                self.deferredModel = option
            } else { self.deferredModel = nil }
        }
    }

    private func turnChanged() {
        if let model = deferredModel, let update = remote.reducer?.sessionUpdate,
           update["operation"].text == "model", update["status"].text == "confirmation_required",
           update["payload"]["model"].text == model.id, let token = update["confirm"].text,
           !token.isEmpty, handledConfirmation != token {
            handledConfirmation = token; deferredModel = nil
            modelConfirmation = HermesModelConfirmation(option: model,
                message: update["confirm_message"].text ?? "Confirm this model change?", token: token)
        }
        drainQueue()
    }

    func answerClarification(_ id: String, answer: String) {
        respond(id) { _ = try await self.remote.answerClarification(id: id, answer: answer) }
    }

    func answerQuestions(_ id: String, answers: [(id: String, answer: String)]) {
        respond(id) { try await self.remote.answerQuestions(id: id, answers: answers) }
    }

    private func respond(_ id: String, action: @escaping @MainActor () async throws -> Void) {
        guard !answering.contains(id), remote.state == .connected else { return }
        answering.insert(id)
        let owner = selectionGeneration
        perform {
            defer { if self.selectionGeneration == owner { self.answering.remove(id) } }
            guard self.selectionGeneration == owner else { throw HermesError.stale }
            try await action()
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
