import Foundation

/// Google Gemini API (`generativelanguage.googleapis.com`).
public struct GeminiClient: HTTPChatAdapter {
    public let baseURL: URL
    public let apiKey: String
    let transport: any HTTPTransport

    public init(baseURL: URL = URL(string: AIProviderKind.gemini.defaultBaseURL)!, apiKey: String,
                transport: any HTTPTransport = URLSessionTransport()) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.transport = transport
    }

    var headers: [String: String] { ["x-goog-api-key": apiKey] }

    static func modelPath(_ model: String) -> String {
        model.hasPrefix("models/") ? model : "models/\(model)"
    }

    func makeRequest(_ request: ChatRequest) throws -> URLRequest {
        var body: [String: Any] = ["contents": Self.contents(for: request)]
        if let system = request.combinedSystem { body["systemInstruction"] = ["parts": [["text": system]]] }
        var config: [String: Any] = [:]
        if let temperature = request.temperature { config["temperature"] = temperature }
        if let maxTokens = request.maxTokens { config["maxOutputTokens"] = maxTokens }
        if !config.isEmpty { body["generationConfig"] = config }
        if !request.tools.isEmpty {
            body["tools"] = [["functionDeclarations": request.tools.map { tool in
                ["name": tool.name, "description": tool.description, "parameters": tool.parameters.anyValue]
            }]]
        }
        var components = URLComponents(url: baseURL.appending(path: "\(Self.modelPath(request.model)):streamGenerateContent"),
                                       resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "alt", value: "sse")]
        return try .json(components.url!, body: body, headers: headers)
    }

    static func contents(for request: ChatRequest) -> [[String: Any]] {
        var toolNames: [String: String] = [:]
        var result: [(role: String, parts: [[String: Any]])] = []
        func append(_ role: String, _ parts: [[String: Any]]) {
            guard !parts.isEmpty else { return }
            if let last = result.last, last.role == role { result[result.count - 1].parts += parts }
            else { result.append((role, parts)) }
        }
        for message in request.conversation {
            switch message.role {
            case .system:
                continue
            case .user:
                var parts: [[String: Any]] = []
                let text = message.textWithInlinedFiles
                if !text.isEmpty { parts.append(["text": text]) }
                for image in message.images {
                    parts.append(["inline_data": ["mime_type": image.mimeType, "data": image.data.base64EncodedString()]])
                }
                append("user", parts)
            case .assistant:
                var parts: [[String: Any]] = []
                if !message.content.isEmpty { parts.append(["text": message.content]) }
                for call in message.toolCalls {
                    toolNames[call.id] = call.name
                    var part: [String: Any] = ["functionCall": ["name": call.name, "args": (JSONValue.parse(call.arguments) ?? [:]).anyValue]]
                    if let signature = call.signature { part["thoughtSignature"] = signature }
                    parts.append(part)
                }
                append("model", parts)
            case .tool:
                let name = message.toolCallID.flatMap { toolNames[$0] } ?? "tool"
                let response = JSONValue.parse(message.content).flatMap { $0.object != nil ? $0 : nil } ?? ["result": .string(message.content)]
                append("user", [["functionResponse": ["name": name, "response": response.anyValue]]])
            }
        }
        return result.map { ["role": $0.role, "parts": $0.parts] }
    }

    func makeParser() -> Parser { Parser() }

    struct Parser: StreamEventParser {
        private var reader = SSELineReader()
        private var stopReason: String?
        private var callCount = 0

        mutating func consume(line: String) throws -> [AIStreamEvent] {
            guard let payload = reader.payload(from: line), let json = JSONValue.parse(payload) else {
                if line.hasPrefix("{") || line.hasPrefix("["), let json = JSONValue.parse(line),
                   let message = (json["error"] ?? json[0]?["error"])?["message"]?.string {
                    throw AIError.provider(message)
                }
                return []
            }
            if let message = json["error"]?["message"]?.string { throw AIError.provider(message) }
            var events: [AIStreamEvent] = []
            let candidate = json["candidates"]?[0]
            for part in candidate?["content"]?["parts"]?.array ?? [] {
                if let call = part["functionCall"] {
                    callCount += 1
                    let id = call["id"]?.string ?? "call_\(callCount)"
                    events.append(.toolCall(AIToolCall(id: id, name: call["name"]?.string ?? "",
                                                       arguments: (call["args"] ?? [:]).jsonString,
                                                       signature: part["thoughtSignature"]?.string)))
                } else if let text = part["text"]?.string, !text.isEmpty {
                    events.append(part["thought"]?.bool == true ? .reasoning(text) : .text(text))
                }
            }
            if let reason = candidate?["finishReason"]?.string { stopReason = reason }
            if let usage = json["usageMetadata"], usage.object != nil, candidate?["finishReason"] != nil {
                events.append(.usage(AIUsage(inputTokens: usage["promptTokenCount"]?.int, outputTokens: usage["candidatesTokenCount"]?.int)))
            }
            return events
        }

        mutating func finish() -> [AIStreamEvent] { [.done(stopReason: stopReason)] }
    }

    public func listModels() async throws -> [AIModelInfo] {
        var components = URLComponents(url: baseURL.appending(path: "models"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "pageSize", value: "1000")]
        let data = try await transport.data(for: .get(components.url!, headers: headers))
        return Self.parseModels(data)
    }

    static func parseModels(_ data: Data) -> [AIModelInfo] {
        let json = JSONValue.parse(String(decoding: data, as: UTF8.self))
        return (json?["models"]?.array ?? []).compactMap { entry in
            guard let name = entry["name"]?.string else { return nil }
            let methods = entry["supportedGenerationMethods"]?.array?.compactMap(\.string) ?? []
            guard methods.isEmpty || methods.contains("generateContent") else { return nil }
            let id = name.hasPrefix("models/") ? String(name.dropFirst(7)) : name
            return AIModelInfo(id: id, displayName: entry["displayName"]?.string)
        }
    }
}
