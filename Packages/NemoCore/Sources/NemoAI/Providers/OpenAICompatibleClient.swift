import Foundation
import NemoCore

/// Chat Completions API: OpenAI, OpenRouter, Groq, Nous, Hermes gateways, Ollama,
/// LM Studio and other compatible servers.
public struct OpenAICompatibleClient: HTTPChatAdapter {
    public let baseURL: URL
    public let apiKey: String?
    public let kind: AIProviderKind
    let transport: any HTTPTransport

    public init(baseURL: URL, apiKey: String?, kind: AIProviderKind = .openAICompatible,
                transport: any HTTPTransport = URLSessionTransport()) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.kind = kind
        self.transport = transport
    }

    var headers: [String: String] {
        var headers: [String: String] = [:]
        if let apiKey, !apiKey.isEmpty { headers["Authorization"] = "Bearer \(apiKey)" }
        if kind == .openRouter {
            headers["HTTP-Referer"] = AppIdentity.websiteURL.absoluteString
            headers["X-Title"] = "Nemo"
        }
        return headers
    }

    func makeRequest(_ request: ChatRequest) throws -> URLRequest {
        var body: [String: Any] = [
            "model": request.model,
            "messages": Self.messages(for: request),
            "stream": true,
        ]
        // Local servers don't all accept stream_options.
        if kind == .openAI || kind == .openRouter { body["stream_options"] = ["include_usage": true] }
        if let temperature = request.temperature { body["temperature"] = temperature }
        if let maxTokens = request.maxTokens {
            body[kind == .openAI ? "max_completion_tokens" : "max_tokens"] = maxTokens
        }
        if !request.tools.isEmpty {
            body["tools"] = request.tools.map { tool in
                ["type": "function",
                 "function": ["name": tool.name, "description": tool.description, "parameters": tool.parameters.anyValue]]
            }
        }
        return try .json(baseURL.appending(path: "chat/completions"), body: body, headers: headers)
    }

    static func messages(for request: ChatRequest) -> [[String: Any]] {
        var result: [[String: Any]] = []
        if let system = request.combinedSystem { result.append(["role": "system", "content": system]) }
        for message in request.conversation {
            switch message.role {
            case .system:
                continue
            case .user:
                let text = message.textWithInlinedFiles
                if message.images.isEmpty {
                    result.append(["role": "user", "content": text])
                } else {
                    var parts: [[String: Any]] = []
                    if !text.isEmpty { parts.append(["type": "text", "text": text]) }
                    for image in message.images {
                        parts.append(["type": "image_url",
                                      "image_url": ["url": "data:\(image.mimeType);base64,\(image.data.base64EncodedString())"]])
                    }
                    result.append(["role": "user", "content": parts])
                }
            case .assistant:
                var entry: [String: Any] = ["role": "assistant", "content": message.content.isEmpty && !message.toolCalls.isEmpty ? NSNull() : message.content]
                if !message.toolCalls.isEmpty {
                    entry["tool_calls"] = message.toolCalls.map { call in
                        ["id": call.id, "type": "function", "function": ["name": call.name, "arguments": call.arguments]]
                    }
                }
                result.append(entry)
            case .tool:
                result.append(["role": "tool", "tool_call_id": message.toolCallID ?? "", "content": message.content])
            }
        }
        return result
    }

    func makeParser() -> Parser { Parser() }

    struct Parser: StreamEventParser {
        private var reader = SSELineReader()
        private var pendingCalls: [Int: (id: String, name: String, arguments: String)] = [:]
        private var stopReason: String?
        private var sawSSE = false
        private var rawBuffer = ""
        private static let maxRawBufferBytes = 2_000_000

        mutating func consume(line: String) throws -> [AIStreamEvent] {
            guard let payload = reader.payload(from: line) else {
                if line.hasPrefix("event:") {
                    sawSSE = true
                    return []
                }
                if line.hasPrefix(":") || sawSSE {
                    return []
                }
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return [] }

                // Some servers return bare single-line or pretty-printed JSON instead of SSE.
                if rawBuffer.isEmpty, trimmed.hasPrefix("{"), let json = JSONValue.parse(trimmed) {
                    return try parseBareJSON(json)
                }
                if rawBuffer.isEmpty {
                    guard trimmed.hasPrefix("{") else { return [] }
                }
                if rawBuffer.utf8.count + line.utf8.count + 1 <= Self.maxRawBufferBytes {
                    rawBuffer += line
                    rawBuffer += "\n"
                }
                if trimmed.hasSuffix("}"), let json = JSONValue.parse(rawBuffer) {
                    rawBuffer = ""
                    return try parseBareJSON(json)
                }
                return []
            }
            sawSSE = true
            rawBuffer = ""
            if payload == "[DONE]" { return finish() }
            guard let json = JSONValue.parse(payload) else { return [] }
            if let error = json["error"] {
                throw AIError.provider(error["message"]?.string ?? error.string ?? payload)
            }
            var events: [AIStreamEvent] = []
            if let choice = json["choices"]?[0] {
                let delta = choice["delta"]
                if let reasoning = delta?["reasoning_content"]?.string ?? delta?["reasoning"]?.string, !reasoning.isEmpty {
                    events.append(.reasoning(reasoning))
                }
                var emittedText = false
                if let text = delta?["content"]?.string, !text.isEmpty {
                    events.append(.text(text))
                    emittedText = true
                }
                if !emittedText, let text = choice["message"]?["content"]?.string, !text.isEmpty {
                    events.append(.text(text))
                }
                for call in delta?["tool_calls"]?.array ?? [] {
                    let index = call["index"]?.int ?? 0
                    var pending = pendingCalls[index] ?? (id: "", name: "", arguments: "")
                    if let id = call["id"]?.string, !id.isEmpty { pending.id = id }
                    if let name = call["function"]?["name"]?.string { pending.name += name }
                    if let arguments = call["function"]?["arguments"]?.string { pending.arguments += arguments }
                    pendingCalls[index] = pending
                }
                if let reason = choice["finish_reason"]?.string {
                    stopReason = reason
                    events += flushToolCalls()
                }
            }
            if let usage = json["usage"], usage.object != nil {
                events.append(.usage(AIUsage(inputTokens: usage["prompt_tokens"]?.int, outputTokens: usage["completion_tokens"]?.int)))
            }
            return events
        }

        private mutating func parseBareJSON(_ json: JSONValue) throws -> [AIStreamEvent] {
            if let message = json["error"]?["message"]?.string ?? json["error"]?.string {
                throw AIError.provider(message)
            }
            var events: [AIStreamEvent] = []
            if let choice = json["choices"]?[0] {
                if let reasoning = choice["message"]?["reasoning_content"]?.string
                    ?? choice["message"]?["reasoning"]?.string,
                   !reasoning.isEmpty {
                    events.append(.reasoning(reasoning))
                }
                if let reason = choice["finish_reason"]?.string {
                    stopReason = reason
                }
            }
            if let text = completionText(in: json), !text.isEmpty {
                events.append(.text(text))
            }
            if let usage = json["usage"], usage.object != nil {
                events.append(.usage(AIUsage(inputTokens: usage["prompt_tokens"]?.int, outputTokens: usage["completion_tokens"]?.int)))
            }
            return events
        }

        private func completionText(in json: JSONValue) -> String? {
            json["choices"]?[0]?["message"]?["content"]?.string
                ?? json["choices"]?[0]?["delta"]?["content"]?.string
                ?? json["response"]?.string
                ?? json["content"]?.string
                ?? json["answer"]?.string
        }

        mutating func finish() -> [AIStreamEvent] {
            var events: [AIStreamEvent] = []
            if !rawBuffer.isEmpty, let json = JSONValue.parse(rawBuffer) {
                rawBuffer = ""
                if let parsed = try? parseBareJSON(json) {
                    events += parsed
                }
            }
            return events + flushToolCalls() + [.done(stopReason: stopReason)]
        }

        private mutating func flushToolCalls() -> [AIStreamEvent] {
            defer { pendingCalls.removeAll() }
            return pendingCalls.sorted { $0.key < $1.key }.map { index, call in
                .toolCall(AIToolCall(id: call.id.isEmpty ? "call_\(index)" : call.id, name: call.name,
                                     arguments: call.arguments.isEmpty ? "{}" : call.arguments))
            }
        }
    }

    public func listModels() async throws -> [AIModelInfo] {
        let data: Data
        do {
            data = try await transport.data(for: .get(baseURL.appending(path: "models"), headers: headers))
        } catch AIError.notSignedIn where kind == .hermesAgent && apiKey?.isEmpty == false {
            throw AIError.invalidConfiguration(
                "Hermes redirected the API request to its dashboard login. Use the Hermes API server's /v1 URL and API_SERVER_KEY, not a dashboard URL or model-provider key. If you use a reverse proxy, route /v1/* to the API server (normally port 8642)."
            )
        }
        return Self.parseModels(data)
    }

    static func parseModels(_ data: Data) -> [AIModelInfo] {
        let json = JSONValue.parse(String(decoding: data, as: UTF8.self))
        let entries = json?["data"]?.array ?? json?["models"]?.array ?? []
        return entries.compactMap { entry in
            guard let id = entry["id"]?.string ?? entry["name"]?.string else { return nil }
            return AIModelInfo(id: id, displayName: entry["name"]?.string)
        }
        .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }
}
