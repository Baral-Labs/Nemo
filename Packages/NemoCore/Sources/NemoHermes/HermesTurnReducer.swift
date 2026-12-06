import Foundation

/// A presentation-independent transcript. The server remains the authority for requests.
public struct HermesTranscriptEvent: Identifiable, Equatable, Sendable {
    public struct Tool: Equatable, Sendable {
        // Older gateways do not report success or failure on tool.complete.
        public enum State: Equatable, Sendable { case running, completed, succeeded, failed }
        public var toolID: String?
        public var name: String?
        public var arguments: HermesJSON
        public var output: HermesJSON
        public var state: State

        public init(toolID: String?, name: String?, arguments: HermesJSON, output: HermesJSON, state: State) {
            self.toolID = toolID; self.name = name; self.arguments = arguments; self.output = output; self.state = state
        }

        public var argumentsSummary: String? { Self.summary(arguments) }
        public var outputSummary: String? { Self.summary(output) }

        private static func summary(_ value: HermesJSON) -> String? {
            guard value != .null else { return nil }
            let text: String
            if let string = value.text { text = string }
            else {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                guard let data = try? encoder.encode(value) else { return nil }
                text = String(decoding: data, as: UTF8.self)
            }
            return text.count > 500 ? String(text.prefix(500)) + "…" : text
        }
    }

    public struct Request: Equatable, Sendable {
        public let id: String
        public let generation: Int?
        public let payload: HermesJSON
        public var settled: Bool
        /// A known answer, if this client submitted it or the server supplied it.
        public var outcome: String? = nil
    }

    public enum Ending: Equatable, Sendable { case finished, interrupted, error(String?) }
    public enum Kind: Equatable, Sendable {
        case user(String)
        case assistant(String, streaming: Bool)
        case reasoning(String)
        case tool(Tool)
        case approval(Request)
        case clarify(Request)
        case turn(Ending)
    }

    public let id: String
    public var kind: Kind
    public var startedAt: Date? = nil
    public var endedAt: Date? = nil

    public init(id: String, kind: Kind, startedAt: Date? = nil, endedAt: Date? = nil) {
        self.id = id; self.kind = kind; self.startedAt = startedAt; self.endedAt = endedAt
    }
}

public struct HermesUsage: Equatable, Sendable {
    public let contextUsed: Int?
    public let contextMax: Int?
    public let input: Int?
    public let output: Int?

    public var fraction: Double? {
        guard let used = contextUsed, used >= 0, let max = contextMax, max > 0 else { return nil }
        return Double(used) / Double(max)
    }
}

/// Folds one runtime's event stream. A new replay epoch requires a new reducer.
public struct HermesTurnReducer: Sendable {
    public struct PersistedTurn: Sendable {
        public let rowIDs: Set<Int>
        public let eventIDs: Set<String>
    }
    public private(set) var items: [HermesTranscriptEvent] = []
    public private(set) var persistedTurns: [PersistedTurn] = []
    public private(set) var usage: HermesUsage?
    public private(set) var isRunning = false
    public private(set) var title: String?
    public private(set) var model: String?
    public private(set) var provider: String?
    public private(set) var cwd: String?
    public private(set) var terminalBackend: String?
    public private(set) var reasoningEffort: String?
    public private(set) var reasoningEffortWire: String?
    public private(set) var turnStartedAt: Date?
    public private(set) var sessionUpdate: HermesJSON?
    public private(set) var reasoningAvailable = false
    public private(set) var generatingTool = false
    public let sessionID: String
    public let storedSessionID: String?
    private var seenSequences: Set<Int> = []
    private var seenRequests: Set<String> = []
    private var nextID = 0
    private var assistantIndexes: [Int] = []
    private var streamIndex: Int?
    private var reasoningIndex: Int?
    private var errorEndedTurn = false
    private var currentTurnStart: Int?
    private var hostRunning: Bool?
    private var awaitingStart = false

    public init(sessionID: String, storedSessionID: String? = nil) {
        self.sessionID = sessionID; self.storedSessionID = storedSessionID
    }

    /// The gateway's message.start carries no user text. Record an outgoing prompt once,
    /// before dispatch, so even an uncertain write is never silently sent a second time.
    public mutating func appendUser(_ text: String) {
        guard !text.isEmpty else { return }
        append(.user(text))
        breakStreams()
    }

    public mutating func markSubmitted() { awaitingStart = true; isRunning = true }

    /// Only a definite rejection can undo the optimistic running state.
    public mutating func rejectSubmission() {
        guard awaitingStart else { return }
        awaitingStart = false
        isRunning = hostRunning == true
    }

    public mutating func apply(_ frame: HermesJSON) {
        guard frame["session_id"].text == sessionID else { return }
        guard let seq = frame["seq"].integer, seq > 0, seenSequences.insert(seq).inserted else { return }
        let payload = frame["payload"]
        switch frame["type"].text {
        case "message.start":
            awaitingStart = false
            isRunning = true
            generatingTool = false
            reasoningAvailable = false
            finishStreaming()
            assistantIndexes = []
            breakStreams()
            errorEndedTurn = false
            currentTurnStart = items.count
        case "message.delta":
            guard let text = payload["text"].text, !text.isEmpty else { return }
            if currentTurnStart == nil { currentTurnStart = items.count }
            if reasoningIndex != nil { breakStreams() }
            if let index = streamIndex, case .assistant(let old, _) = items[index].kind {
                items[index].kind = .assistant(old + text, streaming: true)
            } else {
                let index = items.count
                append(.assistant(text, streaming: true))
                assistantIndexes.append(index)
                streamIndex = index
            }
        case "message.interim":
            guard payload["already_streamed"].flag != true, let text = payload["text"].text, !text.isEmpty else { return }
            if currentTurnStart == nil { currentTurnStart = items.count }
            breakStreams()
            assistantIndexes.append(items.count)
            append(.assistant(text, streaming: false))
        case "reasoning.delta":
            guard let text = payload["text"].text, !text.isEmpty else { return }
            if currentTurnStart == nil { currentTurnStart = items.count }
            streamIndex = nil
            if let index = reasoningIndex, case .reasoning(let old) = items[index].kind {
                items[index].kind = .reasoning(old + text)
            } else {
                reasoningIndex = items.count
                append(.reasoning(text))
                items[items.count - 1].startedAt = Date()
            }
        case "reasoning.available":
            // This notification may repeat the final answer, not reasoning text.
            reasoningAvailable = true
        case "tool.generating":
            generatingTool = true
        case "tool.start":
            generatingTool = false
            if currentTurnStart == nil { currentTurnStart = items.count }
            breakStreams()
            append(.tool(.init(toolID: payload["tool_id"].text, name: payload["name"].text,
                               arguments: payload["args"], output: .null, state: .running)))
        case "tool.complete":
            if currentTurnStart == nil { currentTurnStart = items.count }
            breakStreams()
            let id = payload["tool_id"].text, name = payload["name"].text
            let index = items.indices.reversed().first { index in
                guard case .tool(let tool) = items[index].kind, tool.state == .running else { return false }
                if let id, !id.isEmpty { return tool.toolID == id }
                return tool.name == name
            }
            if let index, case .tool(var tool) = items[index].kind {
                tool.name = name ?? tool.name
                if payload["args"] != .null { tool.arguments = payload["args"] }
                tool.output = payload["result"]
                tool.state = payload["is_error"].flag.map { $0 ? .failed : .succeeded } ?? .completed
                items[index].kind = .tool(tool)
            } else {
                append(.tool(.init(toolID: id, name: name, arguments: payload["args"],
                                   output: payload["result"],
                                   state: payload["is_error"].flag.map { $0 ? .failed : .succeeded } ?? .completed)))
            }
        case "approval.request", "clarify.request":
            let type = frame["type"].text ?? ""
            guard let id = payload["prompt_id"].text else { return }
            addRequest(id: id, approval: type == "approval.request", payload: payload,
                       generation: frame["execution_generation"].integer ?? payload["execution_generation"].integer)
        case "approval.settled", "clarify.settled":
            guard let id = payload["prompt_id"].text else { return }
            settleRequest(id: id, approval: frame["type"].text == "approval.settled",
                          outcome: payload["choice"].text ?? payload["answer"].text)
        case "session.usage":
            updateUsage(payload)
            updateUsage(payload["usage"])
        case "session.title":
            if let key = payload["session_id"].text, let storedSessionID, key != storedSessionID { return }
            if let value = payload["title"].text, !value.isEmpty { title = value }
        case "session.updated":
            // Only the fields used for deferred control updates; never interpret unknown data.
            let keys = ["operation", "status", "confirm", "confirm_message", "payload", "effort", "target_model"]
            sessionUpdate = .object(Dictionary(uniqueKeysWithValues: keys.compactMap { key in
                payload[key] == .null ? nil : (key, payload[key])
            }))
        case "session.info":
            updateInfo(payload)
        case "message.complete":
            // Withdrawn queued admissions have no execution generation and are not turns.
            if frame["admission_id"].text != nil, frame["execution_generation"] == .null { return }
            let status = payload["status"].text
            awaitingStart = false
            if let text = payload["text"].text, !text.isEmpty,
               status != "error" || payload["partial"].flag == true {
                if assistantIndexes.isEmpty {
                    append(.assistant(text, streaming: false))
                } else if assistantIndexes.count == 1 {
                    items[assistantIndexes[0]].kind = .assistant(text, streaming: false)
                }
            }
            finishStreaming()
            isRunning = hostRunning == true
            generatingTool = false
            updateUsage(payload["usage"])
            let ending: HermesTranscriptEvent.Ending = status == "interrupted" ? .interrupted
                : status == "error" ? .error(nil) : .finished
            if !errorEndedTurn { append(.turn(ending)) }
            let receipt = payload["persisted_turn"]
            if receipt["complete"].flag == true, let start = currentTurnStart {
                var ids = Set((receipt["row_ids"].list ?? []).compactMap(\.integer))
                if let id = receipt["user_row_id"].integer { ids.insert(id) }
                if let id = receipt["final_assistant_row_id"].integer { ids.insert(id) }
                if !ids.isEmpty {
                    // End markers are not part of persisted history and remain visible.
                    let events = items[start...].filter {
                        if case .turn = $0.kind { return false }; return true
                    }
                    persistedTurns.append(.init(rowIDs: ids, eventIDs: Set(events.map(\.id))))
                }
            }
            assistantIndexes = []
            breakStreams()
            errorEndedTurn = false
            currentTurnStart = nil
        case "error":
            awaitingStart = false
            finishStreaming()
            isRunning = hostRunning == true
            generatingTool = false
            if !errorEndedTurn { append(.turn(.error(payload["message"].text))) }
            errorEndedTurn = true
            breakStreams()
        default: break
        }
    }

    /// On a replay reset, a Dashboard snapshot may contain the current user and
    /// assistant text. Never append its assistant text over replayed deltas.
    public mutating func restoreInFlight(from snapshot: HermesJSON) {
        updateInfo(snapshot["info"])
        if let running = snapshot["running"].flag { isRunning = running }
        guard (snapshot["running"].flag ?? snapshot["info"]["running"].flag) == true else { return }
        let inflight = snapshot["inflight"]
        if let text = inflight["user"].text, !text.isEmpty {
            let position = currentTurnStart ?? items.count
            let alreadyPresent = items[position...].contains { $0.kind == .user(text) }
            if !alreadyPresent {
                nextID += 1
                items.insert(.init(id: "\(nextID)", kind: .user(text)), at: position)
                assistantIndexes = assistantIndexes.map { $0 >= position ? $0 + 1 : $0 }
                if let index = streamIndex, index >= position { streamIndex = index + 1 }
                if let index = reasoningIndex, index >= position { reasoningIndex = index + 1 }
                currentTurnStart = position
            }
        }
        if let text = inflight["assistant"].text, !text.isEmpty {
            if assistantIndexes.isEmpty {
                streamIndex = items.count
                assistantIndexes.append(items.count)
                append(.assistant(text, streaming: true))
            } else if assistantIndexes.count == 1,
                      case .assistant(let streamed, _) = items[assistantIndexes[0]].kind,
                      (text.hasSuffix(streamed) || text.hasPrefix(streamed)) {
                // Snapshot and replay overlap; keep the more complete copy once.
                items[assistantIndexes[0]].kind = .assistant(text, streaming: true)
            }
        }
    }

    /// Persisted tool records, unlike live tool.complete, can carry `is_error`.
    /// The caller can reconcile these after loading the server's history.
    public mutating func reconcilePersistedTool(_ record: HermesJSON) {
        guard let id = record["tid"].text, !id.isEmpty else { return }
        let state: HermesTranscriptEvent.Tool.State
        switch record["is_error"].flag {
        case true: state = .failed
        case false: state = .succeeded
        case nil: state = .completed
        }
        if let index = items.indices.reversed().first(where: {
            if case .tool(let tool) = items[$0].kind { return tool.toolID == id }
            return false
        }), case .tool(var tool) = items[index].kind {
            tool.name = record["name"].text ?? tool.name
            if record["args"] != .null { tool.arguments = record["args"] }
            if record["snippet"] != .null { tool.output = record["snippet"] }
            tool.state = state
            items[index].kind = .tool(tool)
        } else {
            breakStreams()
            append(.tool(.init(toolID: id, name: record["name"].text, arguments: record["args"],
                               output: record["snippet"], state: state)))
        }
    }

    private mutating func append(_ kind: HermesTranscriptEvent.Kind) {
        nextID += 1
        items.append(.init(id: "\(nextID)", kind: kind))
    }

    private mutating func breakStreams() {
        if let index = reasoningIndex, items[index].endedAt == nil { items[index].endedAt = Date() }
        streamIndex = nil; reasoningIndex = nil
    }

    private mutating func updateInfo(_ info: HermesJSON) {
        if let value = info["running"].flag {
            hostRunning = value
            if value { awaitingStart = false }
            if value || !awaitingStart { isRunning = value }
            if !value { finishStreaming(); breakStreams(); generatingTool = false; turnStartedAt = nil }
        }
        if info["running"].flag != false, case .number(let stamp) = info["turn_started_at"], stamp.isFinite, stamp > 0 {
            turnStartedAt = Date(timeIntervalSince1970: stamp)
        }
        if let value = info["title"].text, !value.isEmpty { title = value }
        if let value = info["model"].text, !value.isEmpty { model = value }
        if let value = info["provider"].text, !value.isEmpty { provider = value }
        if let value = info["cwd"].text, !value.isEmpty { cwd = value }
        if let value = info["terminal_backend"].text, !value.isEmpty { terminalBackend = value }
        if let value = info["reasoning_effort"].text, !value.isEmpty { reasoningEffort = value }
        if let value = info["reasoning_effort_wire"].text { reasoningEffortWire = value }
        updateUsage(info["usage"])
    }

    private mutating func finishStreaming() {
        for index in assistantIndexes {
            if case .assistant(let text, _) = items[index].kind { items[index].kind = .assistant(text, streaming: false) }
        }
    }

    private mutating func updateUsage(_ value: HermesJSON) {
        guard value.fields != nil else { return }
        let used = value["context_used"].integer ?? value["last_prompt_tokens"].integer ?? value["context_tokens"].integer
        let max = value["context_max"].integer ?? value["context_length"].integer
        let input = value["input"].integer ?? value["input_tokens"].integer
        let output = value["output"].integer ?? value["output_tokens"].integer
        guard used != nil || max != nil || input != nil || output != nil else { return }
        usage = .init(contextUsed: used ?? usage?.contextUsed, contextMax: max ?? usage?.contextMax,
                      input: input ?? usage?.input, output: output ?? usage?.output)
    }

    public mutating func addRequest(id: String, approval: Bool, payload: HermesJSON, generation: Int? = nil) {
        guard !id.isEmpty else { return }
        let key = (approval ? "approval.request:" : "clarify.request:") + id
        guard seenRequests.insert(key).inserted else { return }
        let request = HermesTranscriptEvent.Request(id: id, generation: generation, payload: payload, settled: false)
        if currentTurnStart == nil { currentTurnStart = items.count }
        breakStreams()
        append(approval ? .approval(request) : .clarify(request))
    }

    /// `approval.pending` returns an approvals array on Hermes Dashboard.
    public mutating func restorePendingApprovals(_ reply: HermesJSON, generation: Int? = nil) {
        for payload in reply["approvals"].list ?? [] {
            guard let id = payload["request_id"].text ?? payload["prompt_id"].text ?? payload["approval_id"].text ?? payload["id"].text else { continue }
            addRequest(id: id, approval: true, payload: payload,
                       generation: payload["execution_generation"].integer ?? generation)
        }
    }

    public mutating func settleRequest(id: String, approval: Bool, outcome: String? = nil) {
        // A cancellation can arrive before an optional pending read returns.
        seenRequests.insert((approval ? "approval.request:" : "clarify.request:") + id)
        for index in items.indices {
            switch items[index].kind {
            case .approval(var request) where approval && request.id == id:
                request.settled = true; request.outcome = outcome ?? request.outcome; items[index].kind = .approval(request)
            case .clarify(var request) where !approval && request.id == id:
                request.settled = true; request.outcome = outcome ?? request.outcome; items[index].kind = .clarify(request)
            default: break
            }
        }
    }

    public mutating func setReasoningEffort(_ value: String) { reasoningEffort = value }

    public mutating func setModel(_ value: String, provider: String?) {
        guard !value.isEmpty else { return }
        model = value
        if let provider, !provider.isEmpty { self.provider = provider }
    }
}
