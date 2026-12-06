import Foundation
import os

/// The wire protocol a provider speaks.
public enum AIWireProtocol: Sendable {
    case openAICompatible, anthropic, gemini, appleOnDevice, copilotACP, claudeCLI, codexCLI
}

/// A kind of model provider. Users add one or more configured providers of each kind.
public enum AIProviderKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case openAI, anthropic, gemini, openRouter, nousResearch, groq, ollama, lmStudio, hermesAgent, openAICompatible
    case appleOnDevice, githubCopilot, claudeSubscription, openAISubscription

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openAI: "OpenAI"
        case .anthropic: "Anthropic"
        case .gemini: "Google Gemini"
        case .openRouter: "OpenRouter"
        case .nousResearch: "Nous Research"
        case .groq: "Groq"
        case .ollama: "Ollama"
        case .lmStudio: "LM Studio"
        case .hermesAgent: "Hermes Agent Gateway"
        case .openAICompatible: "OpenAI-compatible"
        case .appleOnDevice: "Apple Intelligence (on-device)"
        case .githubCopilot: "GitHub Copilot"
        case .claudeSubscription: "Claude (Subscription)"
        case .openAISubscription: "OpenAI (Subscription)"
        }
    }

    public var wireProtocol: AIWireProtocol {
        switch self {
        case .anthropic: .anthropic
        case .gemini: .gemini
        case .appleOnDevice: .appleOnDevice
        case .githubCopilot: .copilotACP
        case .claudeSubscription: .claudeCLI
        case .openAISubscription: .codexCLI
        default: .openAICompatible
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .openAI: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta"
        case .openRouter: "https://openrouter.ai/api/v1"
        case .nousResearch: "https://inference-api.nousresearch.com/v1"
        case .groq: "https://api.groq.com/openai/v1"
        case .ollama: "http://localhost:11434/v1"
        case .lmStudio: "http://localhost:1234/v1"
        case .hermesAgent: "http://localhost:8642/v1"
        case .openAICompatible, .appleOnDevice, .githubCopilot, .claudeSubscription, .openAISubscription: ""
        }
    }

    public var requiresAPIKey: Bool {
        switch self {
        case .ollama, .lmStudio, .openAICompatible, .appleOnDevice, .githubCopilot, .claudeSubscription, .openAISubscription: false
        default: true
        }
    }

    /// Driven through a locally installed CLI that handles its own sign-in.
    public var usesCLI: Bool { self == .githubCopilot || self == .claudeSubscription || self == .openAISubscription }
    public var usesAPIKey: Bool { !isOnDevice && !usesCLI }
    public var hasEditableBaseURL: Bool { usesAPIKey }
    /// Data never leaves the Mac.
    public var isOnDevice: Bool { self == .appleOnDevice }
    /// Runs against a server on this machine (still private, but not Apple's model).
    public var isLocal: Bool { self == .ollama || self == .lmStudio || self == .appleOnDevice }

    /// Whether Nemo sends tool definitions to this provider. Copilot calls Nemo's tools through a private
    /// MCP endpoint and Apple's on-device model through FoundationModels tools (both ``HostedToolCall``).
    public var supportsTools: Bool { self != .hermesAgent }
    /// Whether this provider can run scheduled tasks, which work alone with the full tool set. The
    /// on-device model's context is too small for that.
    public var runsScheduledTasks: Bool { supportsTools && !isOnDevice }

    public var symbolName: String {
        switch self {
        case .appleOnDevice: "apple.intelligence"
        case .githubCopilot: "chevron.left.forwardslash.chevron.right"
        case .claudeSubscription, .openAISubscription: "terminal"
        case .ollama, .lmStudio: "desktopcomputer"
        case .hermesAgent: "network"
        case .openAICompatible: "server.rack"
        default: "sparkles"
        }
    }

    /// Where to create an API key.
    public var keyURL: URL? {
        switch self {
        case .openAI: URL(string: "https://platform.openai.com/api-keys")
        case .anthropic: URL(string: "https://console.anthropic.com/settings/keys")
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        case .openRouter: URL(string: "https://openrouter.ai/keys")
        case .nousResearch: URL(string: "https://portal.nousresearch.com")
        case .groq: URL(string: "https://console.groq.com/keys")
        default: nil
        }
    }

    /// Reasonable starting models, used until the user fetches the live list.
    public var suggestedModels: [String] {
        switch self {
        case .openAI: ["gpt-5", "gpt-5-mini"]
        case .anthropic: ["claude-sonnet-4-5", "claude-haiku-4-5"]
        case .gemini: ["gemini-2.5-pro", "gemini-2.5-flash"]
        case .openRouter: ["openai/gpt-5", "anthropic/claude-sonnet-4.5", "nousresearch/hermes-4-405b"]
        case .nousResearch: ["Hermes-4-405B", "Hermes-4-70B"]
        case .hermesAgent: []
        case .appleOnDevice: [AppleOnDevice.modelID]
        case .claudeSubscription: ["sonnet", "opus", "haiku"]
        case .openAISubscription: ["gpt-5.3-codex", "gpt-5.4", "gpt-5.1-codex-mini"]
        default: []
        }
    }
}

/// A user-configured provider. Secrets are not stored here; see ``AIKeyStore``.
public struct AIProviderConfig: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var kind: AIProviderKind
    public var name: String
    public var baseURL: String
    public var models: [String]
    /// Path to the `copilot` binary; nil means auto-detect.
    public var executablePath: String?
    /// The endpoint owns the agent loop and executes its own tools. `nil` uses the provider default.
    public var runsAgentRemotely: Bool?

    public init(id: String = UUID().uuidString, kind: AIProviderKind, name: String? = nil, baseURL: String? = nil,
                models: [String]? = nil, executablePath: String? = nil, runsAgentRemotely: Bool? = nil) {
        self.id = id
        self.kind = kind
        self.name = name ?? kind.displayName
        self.baseURL = baseURL ?? kind.defaultBaseURL
        self.models = models ?? kind.suggestedModels
        self.executablePath = executablePath
        self.runsAgentRemotely = runsAgentRemotely
    }

    public var usesRemoteAgent: Bool { runsAgentRemotely ?? (kind == .hermesAgent) }
    public var supportsLocalTools: Bool { kind.supportsTools && !usesRemoteAgent }
    public var runsScheduledTasks: Bool { supportsLocalTools && kind.runsScheduledTasks }

    public var resolvedBaseURL: URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        var value = trimmed.isEmpty ? kind.defaultBaseURL : trimmed
        while value.hasSuffix("/") { value.removeLast() }
        var url = URL(string: value)
        if kind == .hermesAgent,
           let current = url,
           current.path.split(separator: "/").last?.lowercased() != "v1" {
            url = current.appending(path: "v1")
        }
        return url
    }

    /// The base URL must be http(s).
    public func validatedBaseURL() throws -> URL {
        guard let url = resolvedBaseURL, let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host()?.isEmpty == false else {
            throw AIError.invalidConfiguration("Set a valid http(s) base URL for \(name) in Settings › AI.")
        }
        return url
    }

    static func isLoopback(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }
}

/// A specific model on a specific configured provider.
public struct AIModelRef: Codable, Sendable, Hashable {
    public var providerID: String
    public var modelID: String

    public init(providerID: String, modelID: String) {
        self.providerID = providerID
        self.modelID = modelID
    }

    /// Stable string form for preferences: `<providerID>|<modelID>`.
    public var storageKey: String { "\(providerID)|\(modelID)" }

    public init?(storageKey: String) {
        guard let separator = storageKey.firstIndex(of: "|") else { return nil }
        providerID = String(storageKey[..<separator])
        modelID = String(storageKey[storageKey.index(after: separator)...])
        guard !providerID.isEmpty, !modelID.isEmpty else { return nil }
    }
}

public struct AIModelInfo: Sendable, Hashable, Identifiable {
    public var id: String
    public var displayName: String

    public init(id: String, displayName: String? = nil) {
        self.id = id
        self.displayName = displayName ?? id
    }
}

public struct AIAttachment: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable { case image, text }
    public var id: UUID
    public var kind: Kind
    public var name: String
    public var mimeType: String
    public var data: Data

    public init(id: UUID = UUID(), kind: Kind, name: String, mimeType: String, data: Data) {
        self.id = id
        self.kind = kind
        self.name = name
        self.mimeType = mimeType
        self.data = data
    }

    public static func text(_ text: String, name: String) -> AIAttachment {
        AIAttachment(kind: .text, name: name, mimeType: "text/plain", data: Data(text.utf8))
    }

    public var text: String? { kind == .text ? String(decoding: data, as: UTF8.self) : nil }
}

public struct AIToolCall: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    /// JSON object text.
    public var arguments: String
    /// Opaque provider token that must be echoed back with the call (Gemini thought signatures).
    public var signature: String?

    public init(id: String, name: String, arguments: String, signature: String? = nil) {
        self.id = id
        self.name = name
        self.arguments = arguments
        self.signature = signature
    }
}

public struct AIToolDefinition: Sendable, Hashable {
    public var name: String
    public var description: String
    /// JSON Schema for the arguments object.
    public var parameters: JSONValue

    public init(name: String, description: String, parameters: JSONValue = ["type": "object", "properties": [:]]) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

public struct ChatMessage: Codable, Sendable, Hashable, Identifiable {
    public enum Role: String, Codable, Sendable { case system, user, assistant, tool }

    public var id: UUID
    public var role: Role
    public var content: String
    public var attachments: [AIAttachment]
    public var toolCalls: [AIToolCall]
    public var toolCallID: String?
    public var createdAt: Date

    public init(id: UUID = UUID(), role: Role, content: String, attachments: [AIAttachment] = [],
                toolCalls: [AIToolCall] = [], toolCallID: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.role = role
        self.content = content
        self.attachments = attachments
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
        self.createdAt = createdAt
    }

    public static func user(_ text: String, attachments: [AIAttachment] = []) -> ChatMessage {
        ChatMessage(role: .user, content: text, attachments: attachments)
    }
    public static func assistant(_ text: String, toolCalls: [AIToolCall] = []) -> ChatMessage {
        ChatMessage(role: .assistant, content: text, toolCalls: toolCalls)
    }
    public static func tool(_ content: String, callID: String) -> ChatMessage {
        ChatMessage(role: .tool, content: content, toolCallID: callID)
    }
    public static func system(_ text: String) -> ChatMessage { ChatMessage(role: .system, content: text) }

    /// Content with text attachments inlined; images are sent separately by each adapter.
    public var textWithInlinedFiles: String {
        let files = attachments.compactMap { attachment in
            attachment.text.map { "<file name=\"\(attachment.name)\">\n\($0)\n</file>" }
        }
        return (files + [content]).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    public var images: [AIAttachment] { attachments.filter { $0.kind == .image } }
}

public struct ChatRequest: Sendable {
    public var model: String
    public var system: String?
    public var messages: [ChatMessage]
    public var tools: [AIToolDefinition]
    public var temperature: Double?
    public var maxTokens: Int?

    public init(model: String, system: String? = nil, messages: [ChatMessage], tools: [AIToolDefinition] = [],
                temperature: Double? = nil, maxTokens: Int? = nil) {
        self.model = model
        self.system = system
        self.messages = messages
        self.tools = tools
        self.temperature = temperature
        self.maxTokens = maxTokens
    }

    /// System text from `system` plus any `.system` messages.
    var combinedSystem: String? {
        let parts = ([system] + messages.filter { $0.role == .system }.map(\.content))
            .compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    var conversation: [ChatMessage] { messages.filter { $0.role != .system } }
}

public struct AIUsage: Sendable, Hashable {
    public var inputTokens: Int?
    public var outputTokens: Int?

    public init(inputTokens: Int? = nil, outputTokens: Int? = nil) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }
}

public enum AIStreamEvent: Sendable, Hashable {
    case text(String)
    case reasoning(String)
    case toolCall(AIToolCall)
    /// A tool call the provider makes in the middle of its own turn and waits on, instead of ending
    /// the turn (GitHub Copilot runs its own agent loop). Run it and call `resolve`.
    case hostedToolCall(HostedToolCall)
    case usage(AIUsage)
    case done(stopReason: String?)
}

/// A tool call the provider is blocked on. Resolve it exactly once; later calls are ignored, and a
/// call that is dropped without an answer resolves itself with an error so the provider never hangs.
public final class HostedToolCall: Sendable, Hashable {
    public let call: AIToolCall
    private let reply: @Sendable (String, Bool) -> Void
    private let resolved = OSAllocatedUnfairLock(initialState: false)

    public init(call: AIToolCall, reply: @escaping @Sendable (_ result: String, _ isError: Bool) -> Void) {
        self.call = call
        self.reply = reply
    }

    public func resolve(_ result: String, isError: Bool) {
        let first = resolved.withLock { done in
            defer { done = true }
            return !done
        }
        if first { reply(result, isError) }
    }

    deinit { resolve("Error: the tool call was not handled.", isError: true) }

    public static func == (lhs: HostedToolCall, rhs: HostedToolCall) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

public enum AIError: LocalizedError, Sendable, Equatable {
    case missingAPIKey(String)
    case invalidConfiguration(String)
    case http(status: Int, message: String)
    case provider(String)
    case notSignedIn(String)
    case rateLimited(String)
    case unavailable(String)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider): "Add an API key for \(provider) in Settings › AI."
        case .invalidConfiguration(let message): message
        case .http(let status, let message): message.isEmpty ? "The provider returned HTTP \(status)." : "HTTP \(status): \(message)"
        case .provider(let message): message
        case .notSignedIn(let message): message
        case .rateLimited(let message): message
        case .unavailable(let message): message
        case .decoding(let message): "Couldn't read the provider's response: \(message)"
        }
    }
}

/// Anything that can stream a chat completion.
public protocol AIClient: Sendable {
    func stream(_ request: ChatRequest) -> AsyncThrowingStream<AIStreamEvent, Error>
    func listModels() async throws -> [AIModelInfo]
}

extension AIClient {
    /// Collects a full, non-streamed text answer.
    public func complete(_ request: ChatRequest) async throws -> String {
        var text = ""
        for try await event in stream(request) {
            if case .text(let chunk) = event { text += chunk }
        }
        return text
    }

    /// Test a configured model, or discover one first when the provider has none.
    public func testConnection(model: String?) async throws -> (reply: String, discoveredModels: [AIModelInfo]?) {
        let discovered: [AIModelInfo]?
        let selected: String
        if let model, !model.isEmpty {
            selected = model
            discovered = nil
        } else {
            let models = try await listModels()
            guard let first = models.first else {
                throw AIError.unavailable("The provider returned no models. Check the endpoint and try Fetch Models.")
            }
            selected = first.id
            discovered = models
        }
        let reply = try await complete(ChatRequest(
            model: selected, messages: [.user("Reply with the single word: ok")], maxTokens: 16
        )).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty else {
            throw AIError.unavailable("The provider returned an empty response. Check the model and endpoint.")
        }
        return (reply, discovered)
    }
}
