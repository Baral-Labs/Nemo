import Foundation

/// A presentation-independent transcript. Raw request data is retained for a future UI.
public struct HermesTranscriptEvent: Identifiable, Equatable, Sendable {
    public struct Tool: Equatable, Sendable {
        // The live tool.complete event does not report success or failure in Hermex.
        public enum State: Equatable, Sendable { case running, completed, succeeded, failed }
        public var toolID: String?
        public var name: String?
        public var arguments: HermesJSON
        public var output: HermesJSON
        public var state: State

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
}

public struct HermesUsage: Equatable, Sendable {
    public let contextUsed: Int?
    public let contextMax: Int?
    public let input: Int?
    public let output: Int?
}

/// Folds one runtime's event stream. A new replay epoch requires a new reducer.
public struct HermesTurnReducer: Sendable {
    public private(set) var items: [HermesTranscriptEvent] = []
    public private(set) var usage: HermesUsage?
    public let sessionID: String
    private var seenSequences: Set<Int> = []
    private var seenRequests: Set<String> = []
    private var nextID = 0
    private var assistantIndexes: [Int] = []
    private var streamIndex: Int?
    private var reasoningIndex: Int?
    private var errorEndedTurn = false
    private var currentTurnStart: Int?

    public init(sessionID: String) { self.sessionID = sessionID }

    /// The gateway's message.start carries no user text. Record an outgoing prompt once,
    /// before dispatch, so even an uncertain write is never silently sent a second time.
    public mutating func appendUser(_ text: String) {
        guard !text.isEmpty else { return }
        append(.user(text))
        breakStreams()
    }

    public mutating func apply(_ frame: HermesJSON) {
        guard frame["session_id"].text == sessionID else { return }
        guard let seq = frame["seq"].integer, seq > 0, seenSequences.insert(seq).inserted else { return }
        let payload = frame["payload"]
        switch frame["type"].text {
        case "message.start":
            finishStreaming()
            assistantIndexes = []
            breakStreams()
            errorEndedTurn = false
            currentTurnStart = items.count
        case "message.delta":
            guard let text = payload["text"].text, !text.isEmpty else { return }
            if currentTurnStart == nil { currentTurnStart = items.count }
            reasoningIndex = nil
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
            }
        case "tool.start":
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
                tool.state = .completed
                items[index].kind = .tool(tool)
            } else {
                append(.tool(.init(toolID: id, name: name, arguments: payload["args"],
                                   output: payload["result"], state: .completed)))
            }
        case "approval.request", "clarify.request":
            guard let id = payload["prompt_id"].text, !id.isEmpty else { return }
            let type = frame["type"].text ?? ""
            guard seenRequests.insert(type + ":" + id).inserted else { return }
            let request = HermesTranscriptEvent.Request(id: id, generation: frame["execution_generation"].integer,
                                                        payload: payload, settled: false)
            if currentTurnStart == nil { currentTurnStart = items.count }
            breakStreams()
            append(type == "approval.request" ? .approval(request) : .clarify(request))
        case "approval.settled", "clarify.settled":
            guard let id = payload["prompt_id"].text else { return }
            settleRequest(id: id, approval: frame["type"].text == "approval.settled")
        case "session.usage":
            updateUsage(payload["usage"])
        case "message.complete":
            // Withdrawn queued admissions have no execution generation and are not turns.
            if frame["admission_id"].text != nil, frame["execution_generation"] == .null { return }
            let status = payload["status"].text
            if let text = payload["text"].text, !text.isEmpty,
               status != "error" || payload["partial"].flag == true {
                if assistantIndexes.isEmpty {
                    append(.assistant(text, streaming: false))
                } else if assistantIndexes.count == 1 {
                    items[assistantIndexes[0]].kind = .assistant(text, streaming: false)
                }
            }
            finishStreaming()
            updateUsage(payload["usage"])
            let ending: HermesTranscriptEvent.Ending = status == "interrupted" ? .interrupted
                : status == "error" ? .error(nil) : .finished
            if !errorEndedTurn { append(.turn(ending)) }
            assistantIndexes = []
            breakStreams()
            errorEndedTurn = false
            currentTurnStart = nil
        case "error":
            finishStreaming()
            if !errorEndedTurn { append(.turn(.error(payload["message"].text))) }
            errorEndedTurn = true
            breakStreams()
        default: break
        }
    }

    /// On a replay reset, a Dashboard snapshot may contain the current user and
    /// assistant text. Never append its assistant text over replayed deltas.
    public mutating func restoreInFlight(from snapshot: HermesJSON) {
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

    private mutating func breakStreams() { streamIndex = nil; reasoningIndex = nil }

    private mutating func finishStreaming() {
        for index in assistantIndexes {
            if case .assistant(let text, _) = items[index].kind { items[index].kind = .assistant(text, streaming: false) }
        }
    }

    private mutating func updateUsage(_ value: HermesJSON) {
        guard value.fields != nil else { return }
        let used = value["context_used"].integer, max = value["context_max"].integer
        let input = value["input"].integer, output = value["output"].integer
        guard used != nil || max != nil || input != nil || output != nil else { return }
        usage = .init(contextUsed: used ?? usage?.contextUsed, contextMax: max ?? usage?.contextMax,
                      input: input ?? usage?.input, output: output ?? usage?.output)
    }

    private mutating func settleRequest(id: String, approval: Bool) {
        for index in items.indices {
            switch items[index].kind {
            case .approval(var request) where approval && request.id == id:
                request.settled = true; items[index].kind = .approval(request)
            case .clarify(var request) where !approval && request.id == id:
                request.settled = true; items[index].kind = .clarify(request)
            default: break
            }
        }
    }
}
