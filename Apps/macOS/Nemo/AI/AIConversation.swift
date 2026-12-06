import Foundation
import Observation
import OSLog
import NemoAI
import NemoAgent
import NemoCore

/// One streamed AI conversation: the transcript, the answer in progress, and the model it uses.
/// Quick AI and the chat window both drive one of these.
@MainActor @Observable
final class AIConversation {
    private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "AI")

    private(set) var messages: [ChatMessage] = []
    /// The answer streaming in, shown after `messages` until it completes.
    private(set) var streamingText = ""
    private(set) var isStreaming = false
    private(set) var error: String?
    /// The model to use; `nil` follows the default model in Settings › AI.
    var model: AIModelRef?
    var system: String?
    /// Called after the transcript settles (a prompt was added, an answer finished, or a retry trimmed it).
    @ObservationIgnored var onMessagesChanged: (([ChatMessage]) -> Void)?
    /// A tool call waiting for the user to approve or deny it.
    private(set) var pendingApproval: ToolApprovalRequest?
    /// The tool call running now, if any.
    private(set) var runningToolCallID: String?
    /// Tool calls in this session whose result was an error (not persisted).
    private(set) var failedToolCallIDs: Set<String> = []
    /// Whether this conversation may use agent tools (when enabled in Settings and the model supports them).
    let allowsTools: Bool

    private var task: Task<Void, Never>?
    /// Streamed text not yet shown: chunks are coalesced so the Markdown re-renders at most ~30 times a second.
    @ObservationIgnored private var pendingText = ""
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var lastFlush = ContinuousClock.now
    private static let flushInterval = Duration.milliseconds(33)

    init(system: String? = nil, model: AIModelRef? = nil, allowsTools: Bool = true) {
        self.system = system
        self.model = model
        self.allowsTools = allowsTools
    }

    var isEmpty: Bool { messages.isEmpty && streamingText.isEmpty && error == nil }

    /// The newest assistant text, including one still streaming.
    var lastAnswer: String? {
        if isStreaming, !streamingText.isEmpty { return streamingText }
        return messages.last { $0.role == .assistant && !$0.content.isEmpty }?.content
    }

    /// The model actually used: the chosen one, else the default.
    var resolvedModel: AIModelRef? {
        let configuration = AISettings.shared.configuration
        guard let (provider, model) = configuration.resolve(model) else { return nil }
        return AIModelRef(providerID: provider.id, modelID: model)
    }

    var modelName: String {
        guard let ref = resolvedModel else { return "No model" }
        return AISettings.shared.configuration.displayName(for: ref)
    }

    func ask(_ prompt: String, attachments: [AIAttachment] = []) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        stop()
        messages.append(.user(trimmed, attachments: attachments))
        onMessagesChanged?(messages)
        generate()
    }

    /// Asks the last question again, replacing its answer (after an error or a model change).
    func retry() {
        stop()
        while let last = messages.last, last.role != .user { messages.removeLast() }
        guard !messages.isEmpty else { return }
        onMessagesChanged?(messages)
        generate()
    }

    /// Replaces an earlier prompt and everything after it with `text`, then asks again.
    func edit(_ messageID: UUID, to text: String) {
        guard let index = messages.firstIndex(where: { $0.id == messageID && $0.role == .user }) else { return }
        stop()
        let attachments = messages[index].attachments
        messages.removeSubrange(index...)
        ask(text, attachments: attachments)
    }

    /// Replaces the transcript with a saved one without notifying `onMessagesChanged`.
    func load(_ messages: [ChatMessage]) {
        stop()
        self.messages = messages
        error = nil
    }

    /// Answers the pending tool approval.
    func approve(_ decision: ApprovalDecision) {
        guard let request = pendingApproval else { return }
        pendingApproval = nil
        request.resolve(decision)
    }

    /// Stops the answer in progress, keeping what arrived so far.
    func stop() {
        approve(.deny)
        runningToolCallID = nil
        guard let task else { return }
        task.cancel()
        self.task = nil
        finishStreaming()
    }

    func reset() {
        stop()
        messages = []
        failedToolCallIDs = []
        error = nil
    }

    private func generate() {
        error = nil
        streamingText = ""
        discardPending()
        if performMemoryCommand() { return }
        let client: any AIClient
        let modelID: String
        let provider: AIProviderConfig
        do {
            (client, modelID, provider) = try AISettings.shared.client(for: model)
        } catch {
            self.error = error.localizedDescription
            return
        }
        let useTools = allowsTools && AISettings.shared.configuration.toolsEnabled && provider.supportsLocalTools
        // A stopped run can leave tool calls without results, which providers reject; models without
        // tools can't read tool turns at all.
        let transcript = useTools ? messages.closingUnansweredToolCalls() : messages.flattenedForChat()
        let base = useTools ? AgentPrompt.system(system) : system
        let request = ChatRequest(model: modelID, system: allowsTools ? AgentServices.systemPrompt(base) : base,
                                  messages: transcript)
        let priorAssistantCount = messages.count { $0.role == .assistant }
        isStreaming = true
        task = Task { [weak self] in
            do {
                if useTools {
                    await MCPService.shared.start()
                    guard !Task.isCancelled else { return }
                    let loop = AgentLoop(client: client, registry: AgentServices.activeRegistry(for: provider.kind),
                                         knownTools: AgentServices.registry,
                                         policy: AgentServices.policy, audit: AgentServices.audit)
                    for try await event in loop.run(request) {
                        guard let self, !Task.isCancelled else { return }
                        self.handle(event)
                    }
                } else {
                    for try await event in client.stream(request) {
                        guard let self, !Task.isCancelled else { return }
                        if case .text(let chunk) = event { self.append(chunk) }
                    }
                }
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                Self.logger.error("AI request failed: \(error.localizedDescription, privacy: .private)")
                self.error = error.localizedDescription
            }
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            if self.error == nil,
               self.streamingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               self.pendingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               self.messages.count(where: { $0.role == .assistant }) == priorAssistantCount {
                self.error = "The provider completed without returning assistant text. Check the provider URL, model and authentication."
            }
            self.finishStreaming()
        }
    }

    /// Handles a last message like "remember that …" or "what do you know about me?" without the model, so
    /// memory works the same with every model. Records it as a tool step so it shows like any other.
    private func performMemoryCommand() -> Bool {
        guard allowsTools, let last = messages.last, last.role == .user, last.attachments.isEmpty,
              let command = MemoryCommand.parse(last.content) else { return false }
        let (name, arguments) = command.toolCall
        let call = AIToolCall(id: "call_\(UUID().uuidString.prefix(8).lowercased())", name: name, arguments: arguments.jsonString)
        guard AISettings.shared.configuration.memoryEnabled else {
            messages.append(.assistant("Memory is off, so I can't save or look up anything about you. Turn it "
                + "on in Settings › AI › Memory."))
            onMessagesChanged?(messages)
            return true
        }
        let outcome = command.perform(on: AgentServices.memory)
        let risk = AgentServices.registry[name]?.risk ?? .write
        AgentServices.audit.record(AuditLog.Entry(tool: name, risk: risk, arguments: call.arguments,
                                                  outcome: outcome.isError ? .failed : .automatic,
                                                  result: outcome.result))
        if outcome.isError { failedToolCallIDs.insert(call.id) }
        messages.append(.assistant("", toolCalls: [call]))
        messages.append(.tool(outcome.result, callID: call.id))
        messages.append(.assistant(outcome.reply))
        onMessagesChanged?(messages)
        return true
    }

    private func handle(_ event: AgentEvent) {
        switch event {
        case .text(let chunk):
            append(chunk)
        case .message(var message):
            // The step's streamed text arrives again inside its assistant message.
            discardPending()
            streamingText = ""
            if message.role == .assistant {
                message.content = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if message.content.isEmpty && message.toolCalls.isEmpty { return }
            }
            messages.append(message)
            onMessagesChanged?(messages)
        case .approval(let request):
            pendingApproval?.resolve(.deny)
            pendingApproval = request
        case .toolStarted(let call):
            runningToolCallID = call.id
        case .toolFinished(let callID, let isError):
            if runningToolCallID == callID { runningToolCallID = nil }
            if isError { failedToolCallIDs.insert(callID) }
        case .toolDenied:
            break
        }
    }

    private func append(_ chunk: String) {
        pendingText += chunk
        if ContinuousClock.now - lastFlush >= Self.flushInterval {
            flushPending()
        } else if flushTask == nil {
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: Self.flushInterval)
                guard !Task.isCancelled else { return }
                self?.flushPending()
            }
        }
    }

    private func flushPending() {
        flushTask?.cancel()
        flushTask = nil
        lastFlush = .now
        guard !pendingText.isEmpty else { return }
        streamingText += pendingText
        pendingText = ""
    }

    private func discardPending() {
        flushTask?.cancel()
        flushTask = nil
        pendingText = ""
    }

    private func finishStreaming() {
        flushPending()
        let text = streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
        streamingText = ""
        if !text.isEmpty {
            messages.append(.assistant(text))
            onMessagesChanged?(messages)
        }
        pendingApproval = nil
        runningToolCallID = nil
        isStreaming = false
    }
}
