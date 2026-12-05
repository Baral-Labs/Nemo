import Foundation
import NemoAI

/// The user's answer to a tool approval prompt.
public enum ApprovalDecision: Sendable, Equatable {
    case allowOnce
    case allowAlways
    case deny
}

/// A tool call waiting for the user. Call `resolve` once; later calls are ignored.
public struct ToolApprovalRequest: Sendable, Identifiable {
    public let id: String
    public let call: AIToolCall
    public let toolTitle: String
    public let summary: String
    public let risk: ToolRisk
    /// Whether "Always Allow" can be offered (write tools only).
    public let canAlwaysAllow: Bool
    private let continuation: AsyncStream<ApprovalDecision>.Continuation

    init(call: AIToolCall, tool: any AgentTool, summary: String, continuation: AsyncStream<ApprovalDecision>.Continuation) {
        id = call.id
        self.call = call
        toolTitle = tool.title
        self.summary = summary
        risk = tool.risk
        canAlwaysAllow = tool.risk == .write
        self.continuation = continuation
    }

    public func resolve(_ decision: ApprovalDecision) {
        continuation.yield(decision)
        continuation.finish()
    }
}

public enum AgentEvent: Sendable {
    /// Streamed answer text for the step in progress.
    case text(String)
    /// A finished message to append to the transcript: an assistant turn (maybe with tool calls)
    /// or a tool result. Streamed text for the step is included in the assistant message.
    case message(ChatMessage)
    /// A tool call needs the user's approval before it runs.
    case approval(ToolApprovalRequest)
    case toolStarted(AIToolCall)
    case toolFinished(callID: String, isError: Bool)
    /// An unattended run refused a tool call.
    case toolDenied(AIToolCall)
}

/// Runs a model with tools: stream a reply, run the tool calls it asks for, send back the results,
/// and repeat until it answers without calling tools.
public struct AgentLoop: Sendable {
    public var client: any AIClient
    public var registry: ToolRegistry
    /// Every tool that can appear in the transcript, including ones not offered this turn. Taint is
    /// read from this, so narrowing the offered set never clears it.
    public var knownTools: ToolRegistry
    public var policy: ApprovalPolicy
    public var audit: AuditLog?
    /// Set for runs nobody is watching. Nothing is ever prompted; only the listed tools run.
    public var unattended: UnattendedApproval?
    public var maxSteps: Int
    /// Tool results longer than this are cut, to protect the context window.
    public var maxResultLength: Int

    public init(client: any AIClient, registry: ToolRegistry, knownTools: ToolRegistry? = nil,
                policy: ApprovalPolicy, audit: AuditLog? = nil,
                unattended: UnattendedApproval? = nil, maxSteps: Int = 12, maxResultLength: Int = 20_000) {
        self.client = client
        self.registry = registry
        self.knownTools = knownTools ?? registry
        self.policy = policy
        self.audit = audit
        self.unattended = unattended
        self.maxSteps = maxSteps
        self.maxResultLength = maxResultLength
    }

    /// Whether untrusted tool output is already in `messages`. A name that no longer resolves — a
    /// disconnected connector, say — counts as untrusted, because its output can't be vouched for.
    public func isTainted(_ messages: [ChatMessage]) -> Bool {
        messages.contains { message in
            message.toolCalls.contains { call in
                guard let tool = knownTools.resolve(call.name) else { return true }
                return tool.untrustedOutput
            }
        }
    }

    /// Streams the run. `request.messages` is the transcript so far; tools are filled in from the registry.
    public func run(_ request: ChatRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await drive(request, continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func drive(_ initial: ChatRequest, _ out: AsyncThrowingStream<AgentEvent, Error>.Continuation) async throws {
        var request = initial
        request.tools = registry.definitions
        var tainted = isTainted(request.messages)
        var hostedCalls = 0

        for _ in 0..<maxSteps {
            var text = ""
            var calls: [AIToolCall] = []
            for try await event in client.stream(request) {
                switch event {
                case .text(let chunk):
                    text += chunk
                    out.yield(.text(chunk))
                case .toolCall(let call):
                    calls.append(call)
                case .hostedToolCall(let hosted):
                    // The provider is waiting inside its turn: record the text so far with the call,
                    // run the tool now, and hand the result straight back.
                    hostedCalls += 1
                    var call = hosted.call
                    if call.id.isEmpty { call.id = "call_\(UUID().uuidString.prefix(8))" }
                    if let tool = registry.resolve(call.name) { call.name = tool.name }
                    let assistant = ChatMessage.assistant(text, toolCalls: [call])
                    text = ""
                    request.messages.append(assistant)
                    out.yield(.message(assistant))
                    let (result, isError, untrusted): (String, Bool, Bool)
                    if hostedCalls > maxSteps * 4 {
                        (result, isError, untrusted) = ("Error: too many tool calls in one answer. Answer with what you have.", true, false)
                    } else {
                        (result, isError, untrusted) = await execute(call, tainted: tainted, out)
                    }
                    hosted.resolve(result, isError: isError)
                    try Task.checkCancellation()
                    if untrusted && !isError { tainted = true }
                    let message = ChatMessage.tool(result, callID: call.id)
                    request.messages.append(message)
                    out.yield(.toolFinished(callID: call.id, isError: isError))
                    out.yield(.message(message))
                default:
                    break
                }
            }
            try Task.checkCancellation()

            // Providers may omit or repeat ids; the result must point at a unique call. Near-miss
            // names are repaired so the transcript and approvals show the real tool.
            var seen = Set<String>()
            calls = calls.enumerated().map { index, call in
                var call = call
                if call.id.isEmpty || seen.contains(call.id) { call.id = "call_\(UUID().uuidString.prefix(8))_\(index)" }
                seen.insert(call.id)
                if let tool = registry.resolve(call.name) { call.name = tool.name }
                return call
            }

            let assistant = ChatMessage.assistant(text, toolCalls: calls)
            request.messages.append(assistant)
            out.yield(.message(assistant))
            if calls.isEmpty { return }

            for call in calls {
                let (result, isError, untrusted) = await execute(call, tainted: tainted, out)
                try Task.checkCancellation()
                if untrusted && !isError { tainted = true }
                let message = ChatMessage.tool(result, callID: call.id)
                request.messages.append(message)
                out.yield(.toolFinished(callID: call.id, isError: isError))
                out.yield(.message(message))
            }
        }
        throw AIError.provider("Stopped after \(maxSteps) tool steps without a final answer.")
    }

    /// Runs one call, asking first when the policy requires it. Never throws: failures become results
    /// the model can read and react to.
    private func execute(_ call: AIToolCall, tainted: Bool,
                         _ out: AsyncThrowingStream<AgentEvent, Error>.Continuation) async -> (String, Bool, Bool) {
        guard let tool = registry.resolve(call.name) else {
            let similar = registry.suggestions(for: call.name)
            let hint = similar.isEmpty
                ? "Use only the tools you were given, with their exact names."
                : "Tools with similar names: \(similar.joined(separator: ", ")). Call one of them by its exact name, or answer without it."
            return ("Error: there is no tool named “\(call.name)”. \(hint)", true, false)
        }
        let trimmed = call.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        let arguments: JSONValue
        if trimmed.isEmpty {
            arguments = [:]
        } else if let parsed = JSONValue.parse(trimmed), parsed.object != nil {
            arguments = parsed
        } else {
            record(tool, trimmed, .failed, "Invalid arguments")
            return ("Error: the arguments were not a valid JSON object.", true, false)
        }

        var outcome: AuditLog.Entry.Outcome = .automatic
        if let unattended {
            if let reason = unattended.denialReason(for: tool, tainted: tainted) {
                record(tool, trimmed, .denied, reason)
                out.yield(.toolDenied(call))
                return ("Error: \(reason) Skip this step and continue with what you can do.", true, false)
            }
            outcome = tool.risk == .read ? .automatic : .approved
        } else if policy.requiresApproval(tool, tainted: tainted) {
            let (stream, continuation) = AsyncStream<ApprovalDecision>.makeStream()
            out.yield(.approval(ToolApprovalRequest(call: call, tool: tool, summary: tool.summary(for: arguments),
                                                    continuation: continuation)))
            var decision = ApprovalDecision.deny
            for await answer in stream { decision = answer; break }
            switch decision {
            case .deny:
                record(tool, trimmed, .denied, "")
                return ("The user declined this action. Don't retry it unless they ask.", true, false)
            case .allowAlways:
                policy.allowAlways(tool)
                outcome = .approved
            case .allowOnce:
                outcome = .approved
            }
        }

        out.yield(.toolStarted(call))
        do {
            var result = try await tool.run(arguments)
            if result.count > maxResultLength {
                result = String(result.prefix(maxResultLength)) + "\n…(truncated)"
            }
            if result.isEmpty { result = "Done." }
            record(tool, trimmed, outcome, result)
            return (result, false, tool.untrustedOutput)
        } catch {
            let message = error.localizedDescription
            record(tool, trimmed, .failed, message)
            return ("Error: \(message)", true, false)
        }
    }

    private func record(_ tool: any AgentTool, _ arguments: String, _ outcome: AuditLog.Entry.Outcome, _ result: String) {
        audit?.record(.init(tool: tool.name, risk: tool.risk, arguments: arguments, outcome: outcome, result: result))
    }
}
