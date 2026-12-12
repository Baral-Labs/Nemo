import Foundation

/// Session RPCs ported from Hermex. Commands are never retried after a socket failure.
public enum HermesCall: Equatable, Sendable {
    public struct Image: Equatable, Sendable {
        public let path: String
        public let mime: String
        public init(path: String, mime: String) { self.path = path; self.mime = mime }
    }
    public struct Fence: Equatable, Sendable {
        public let profile: String
        public let generation: Int?
        public init(profile: String, generation: Int?) { self.profile = profile; self.generation = generation }
        var params: [String: HermesJSON] {
            var result: [String: HermesJSON] = ["profile": .string(profile)]
            if let generation { result["execution_generation"] = .number(Double(generation)) }
            return result
        }
    }
    public enum ApprovalChoice: String, Sendable { case once, session, always, deny }
    public enum RequestAnswer: Equatable, Sendable {
        case value(String), answer(String), said(String)
        public var json: HermesJSON {
            switch self {
            case .value(let value): .object(["value": .string(value)])
            case .answer(let answer): .object(["answer": .string(answer)])
            case .said(let said): .object(["said": .string(said)])
            }
        }
    }

    case sessionList(profile: String)
    case profilesList
    case sessionCreate(profile: String)
    case sessionNew(profile: String, cwd: String? = nil)
    case sessionResume(profile: String, sessionID: String, omitMessages: Bool = true)
    case sessionEventsSince(profile: String, sessionID: String, lastSeen: Int, replayEpoch: String?)
    case sessionDetach(profile: String, sessionID: String, subscriptionID: String)
    case sessionActiveList(profile: String? = nil)
    case projectsTree(profile: String)
    case sessionRename(runtime: String, title: String)
    case sessionClose(runtime: String)
    case sessionDelete(profile: String, key: String)
    case sessionMutate(profile: String, runtime: String, revision: Int, generation: Int?, title: String?)
    case modelOptions(sessionID: String, profile: String)
    case configReasoning(sessionID: String, profile: String, effort: String)
    case configModel(sessionID: String, profile: String, value: String, confirm: Bool)
    case mutateModel(profile: String, runtime: String, revision: Int, generation: Int?, model: String, provider: String, confirm: String?)
    case promptSubmit(sessionID: String, text: String, fence: Fence? = nil, images: [Image] = [])
    case fileAttach(sessionID: String, name: String, dataURL: String)
    case sessionSteer(sessionID: String, text: String, fence: Fence? = nil)
    case sessionInterrupt(sessionID: String, fence: Fence? = nil)
    case approvalPending(sessionID: String)
    case approvalRespond(sessionID: String, requestID: String, choice: ApprovalChoice, fence: Fence? = nil)
    case clarifyRespond(sessionID: String, promptID: String, answer: String, fence: Fence)
    case requestAnswer(id: String, result: RequestAnswer)
    case clarifyLock(requestID: String, questionID: String, answer: String)
    case clientCapabilities
    case commandsCatalog(sessionID: String)
    /// A Hermes plugin JSON-RPC method (``plugin.<plugin_id>.<name>``) served by an installed plugin.
    case pluginRPC(method: String, params: [String: HermesJSON])

    public var method: String {
        switch self {
        case .sessionList: "session.list"
        case .profilesList: "profiles.list"
        case .sessionCreate, .sessionNew: "session.create"
        case .sessionResume: "session.resume"
        case .sessionEventsSince: "session.events.since"
        case .sessionDetach: "session.detach"
        case .sessionActiveList: "session.active_list"
        case .projectsTree: "projects.tree"
        case .sessionRename: "session.title"
        case .sessionClose: "session.close"
        case .sessionDelete: "session.delete"
        case .sessionMutate: "session.mutate"
        case .modelOptions: "model.options"
        case .configReasoning, .configModel: "config.set"
        case .mutateModel: "session.mutate"
        case .promptSubmit: "prompt.submit"
        case .fileAttach: "file.attach"
        case .sessionSteer: "session.steer"
        case .sessionInterrupt: "session.interrupt"
        case .approvalPending: "approval.pending"
        case .approvalRespond: "approval.respond"
        case .clarifyRespond: "clarify.respond"
        case .requestAnswer: "request.answer"
        case .clarifyLock: "clarify.lock"
        case .clientCapabilities: "client.capabilities"
        case .commandsCatalog: "commands.catalog"
        case .pluginRPC(let method, _): method
        }
    }

    func params(canonical: Bool) throws -> [String: HermesJSON] {
        var p: [String: HermesJSON]
        switch self {
        case .sessionList(let profile):
            p = ["profile": .string(profile), "title": .string("Bot Chat"), "include_hidden": .bool(true)]
        case .profilesList: p = ["include_sessions": .bool(false)]
        case .sessionCreate(let profile):
            p = ["profile": .string(profile), "title": .string("Bot Chat"), "hidden": .bool(true),
                 "follow_profile_config": .bool(true), "source": .string("gui")]
        case .sessionNew(let profile, let cwd):
            p = ["profile": .string(profile), "source": .string("gui")]
            if let cwd { p["cwd"] = .string(cwd) }
        case .sessionResume(let profile, let id, let omit):
            p = ["profile": .string(profile), "session_id": .string(id), "source": .string("gui")]
            if !canonical { p["close_on_disconnect"] = .bool(false) }
            if omit { p["omit_messages"] = .bool(true) }
        case .sessionEventsSince(let profile, let id, let lastSeen, let epoch):
            guard lastSeen >= 0 else { throw HermesError.unsupported }
            p = ["session_id": .string(id), "last_seen": .number(Double(lastSeen))]
            if canonical {
                p["profile"] = .string(profile)
                if let epoch { p["replay_epoch"] = .string(epoch) }
            }
        case .sessionDetach(let profile, let id, let subscription):
            p = ["profile": .string(profile), "session_id": .string(id), "subscription_id": .string(subscription)]
        case .sessionActiveList(let profile):
            p = profile.map { ["profile": .string($0)] } ?? [:]
        case .projectsTree(let profile): p = ["profile": .string(profile)]
        case .sessionRename(let runtime, let title): p = ["session_id": .string(runtime), "title": .string(title)]
        case .sessionClose(let runtime): p = ["session_id": .string(runtime)]
        case .sessionDelete(let profile, let key): p = ["profile": .string(profile), "session_id": .string(key)]
        case .sessionMutate(let profile, let runtime, let revision, let generation, let title):
            p = ["profile": .string(profile), "session_id": .string(runtime), "request_id": .string(UUID().uuidString),
                 "expected_revision": .number(Double(revision)), "operation": .string(title == nil ? "delete" : "rename"),
                 "payload": .object(title.map { ["title": .string($0)] } ?? [:])]
            if title == nil, let generation { p["expected_generation"] = .number(Double(generation)) }
        case .modelOptions(let id, let profile):
            p = ["session_id": .string(id), "profile": .string(profile)]
        case .configReasoning(let id, let profile, let effort):
            guard ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"].contains(effort) else { throw HermesError.unsupported }
            p = ["session_id": .string(id), "profile": .string(profile), "scope": .string("session"),
                 "key": .string("reasoning"), "value": .string(effort)]
        case .configModel(let id, let profile, let value, let confirm):
            p = ["session_id": .string(id), "profile": .string(profile), "scope": .string("session"),
                 "key": .string("model"), "value": .string(value), "confirm_expensive_model": .bool(confirm)]
        case .mutateModel(let profile, let runtime, let revision, let generation, let model, let provider, let confirm):
            var payload: [String: HermesJSON] = ["model": .string(model), "provider": .string(provider)]
            if let confirm { payload["confirm"] = .string(confirm) }
            p = ["profile": .string(profile), "session_id": .string(runtime), "request_id": .string(UUID().uuidString),
                 "expected_revision": .number(Double(revision)), "operation": .string("model"), "payload": .object(payload)]
            if let generation { p["expected_generation"] = .number(Double(generation)) }
        case .promptSubmit(let id, let text, let fence, let images):
            p = ["session_id": .string(id), "text": .string(text), "queued": .bool(true)]
            if !images.isEmpty { p["attachments"] = .array(images.map { .object(["path": .string($0.path), "mime": .string($0.mime)]) }) }
            if canonical {
                p["submission_id"] = .string(UUID().uuidString)
                if let fence { p["profile"] = .string(fence.profile) }
            }
        case .fileAttach(let id, let name, let dataURL):
            p = ["session_id": .string(id), "name": .string(name), "data_url": .string(dataURL)]
        case .sessionSteer(let id, let text, let fence):
            p = ["session_id": .string(id), "text": .string(text)]
            if canonical, let fence { p.merge(fence.params) { $1 } }
        case .sessionInterrupt(let id, let fence):
            p = ["session_id": .string(id)]
            if canonical, let fence { p.merge(fence.params) { $1 } }
        case .approvalPending(let id): p = ["session_id": .string(id)]
        case .approvalRespond(let id, let request, let choice, let fence):
            p = ["session_id": .string(id), "request_id": .string(request), "choice": .string(choice.rawValue)]
            if canonical, let fence {
                p["request_id"] = nil; p["prompt_id"] = .string(request)
                p.merge(fence.params) { $1 }
            }
        case .clarifyRespond(let id, let prompt, let answer, let fence):
            p = ["session_id": .string(id), "prompt_id": .string(prompt), "answer": .string(answer)]
            p.merge(fence.params) { $1 }
        case .requestAnswer(let id, let result):
            p = ["id": .string(id), "result": result.json]
        case .clarifyLock(let request, let question, let answer):
            p = ["request_id": .string(request), "question_id": .string(question), "answer": .string(answer)]
        case .clientCapabilities: p = ["server_requests": .bool(true)]
        case .commandsCatalog(let id): p = ["session_id": .string(id)]
        case .pluginRPC(let method, let params):
            guard method.hasPrefix("plugin.") else { throw HermesError.unsupported }
            p = params
        }
        return p
    }
}
