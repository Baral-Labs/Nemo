import Foundation

/// Anthropic Messages API.
public struct AnthropicClient: HTTPChatAdapter {
    public static let apiVersion = "2023-06-01"
    public static let defaultMaxTokens = 8192

    public let baseURL: URL
    public let apiKey: String
    let transport: any HTTPTransport

    public init(baseURL: URL = URL(string: AIProviderKind.anthropic.defaultBaseURL)!, apiKey: String,
                transport: any HTTPTransport = URLSessionTransport()) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.transport = transport
    }

    var headers: [String: String] {
        ["x-api-key": apiKey, "anthropic-version": Self.apiVersion]
    }

    func makeRequest(_ request: ChatRequest) throws -> URLRequest {
        var body: [String: Any] = [
            "model": request.model,
            "max_tokens": request.maxTokens ?? Self.defaultMaxTokens,
            "messages": Self.messages(for: request),
            "stream": true,
        ]
        if let system = request.combinedSystem { body["system"] = system }
        if let temperature = request.temperature { body["temperature"] = temperature }
        if !request.tools.isEmpty {
            body["tools"] = request.tools.map { tool in
                ["name": tool.name, "description": tool.description, "input_schema": tool.parameters.anyValue]
            }
        }
        return try .json(baseURL.appending(path: "messages"), body: body, headers: headers)
    }

    /// Anthropic needs strictly alternating roles, and tool results travel as user content blocks.
    static func messages(for request: ChatRequest) -> [[String: Any]] {
        var result: [(role: String, blocks: [[String: Any]])] = []
        func append(_ role: String, _ blocks: [[String: Any]]) {
            guard !blocks.isEmpty else { return }
            if let last = result.last, last.role == role {
                result[result.count - 1].blocks += blocks
            } else {
                result.append((role, blocks))
            }
        }
        for message in request.conversation {
            switch message.role {
            case .system:
                continue
            case .user:
                var blocks: [[String: Any]] = message.images.map { image in
                    ["type": "image", "source": ["type": "base64", "media_type": image.mimeType, "data": image.data.base64EncodedString()]]
                }
                let text = message.textWithInlinedFiles
                if !text.isEmpty { blocks.append(["type": "text", "text": text]) }
                append("user", blocks)
            case .assistant:
                var blocks: [[String: Any]] = []
                if !message.content.isEmpty { blocks.append(["type": "text", "text": message.content]) }
                for call in message.toolCalls {
                    blocks.append(["type": "tool_use", "id": call.id, "name": call.name,
                                   "input": (JSONValue.parse(call.arguments) ?? [:]).anyValue])
                }
                append("assistant", blocks)
            case .tool:
                append("user", [["type": "tool_result", "tool_use_id": message.toolCallID ?? "", "content": message.content]])
            }
        }
        return result.map { entry in
            // Single text blocks collapse to a plain string for readability.
            if entry.blocks.count == 1, entry.blocks[0]["type"] as? String == "text", let text = entry.blocks[0]["text"] {
                return ["role": entry.role, "content": text]
            }
            return ["role": entry.role, "content": entry.blocks]
        }
    }

    func makeParser() -> Parser { Parser() }

    struct Parser: StreamEventParser {
        private var reader = SSELineReader()
        private var toolBlocks: [Int: (id: String, name: String, json: String)] = [:]
        private var stopReason: String?
        private var inputTokens: Int?

        mutating func consume(line: String) throws -> [AIStreamEvent] {
            guard let payload = reader.payload(from: line), let json = JSONValue.parse(payload) else { return [] }
            switch json["type"]?.string {
            case "message_start":
                inputTokens = json["message"]?["usage"]?["input_tokens"]?.int
                return []
            case "content_block_start":
                let index = json["index"]?.int ?? 0
                let block = json["content_block"]
                if block?["type"]?.string == "tool_use" {
                    toolBlocks[index] = (block?["id"]?.string ?? "", block?["name"]?.string ?? "", "")
                }
                if let text = block?["text"]?.string, !text.isEmpty { return [.text(text)] }
                return []
            case "content_block_delta":
                let index = json["index"]?.int ?? 0
                let delta = json["delta"]
                switch delta?["type"]?.string {
                case "text_delta":
                    if let text = delta?["text"]?.string, !text.isEmpty { return [.text(text)] }
                case "thinking_delta":
                    if let text = delta?["thinking"]?.string, !text.isEmpty { return [.reasoning(text)] }
                case "input_json_delta":
                    toolBlocks[index]?.json += delta?["partial_json"]?.string ?? ""
                default:
                    break
                }
                return []
            case "content_block_stop":
                let index = json["index"]?.int ?? 0
                guard let block = toolBlocks.removeValue(forKey: index) else { return [] }
                return [.toolCall(AIToolCall(id: block.id, name: block.name, arguments: block.json.isEmpty ? "{}" : block.json))]
            case "message_delta":
                if let reason = json["delta"]?["stop_reason"]?.string { stopReason = reason }
                if let output = json["usage"]?["output_tokens"]?.int {
                    return [.usage(AIUsage(inputTokens: inputTokens, outputTokens: output))]
                }
                return []
            case "message_stop":
                return finish()
            case "error":
                throw AIError.provider(json["error"]?["message"]?.string ?? payload)
            default:
                return []
            }
        }

        mutating func finish() -> [AIStreamEvent] {
            let pending = toolBlocks.sorted { $0.key < $1.key }.map { _, block in
                AIStreamEvent.toolCall(AIToolCall(id: block.id, name: block.name, arguments: block.json.isEmpty ? "{}" : block.json))
            }
            toolBlocks.removeAll()
            return pending + [.done(stopReason: stopReason)]
        }
    }

    public func listModels() async throws -> [AIModelInfo] {
        var components = URLComponents(url: baseURL.appending(path: "models"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "limit", value: "1000")]
        let data = try await transport.data(for: .get(components.url!, headers: headers))
        let json = JSONValue.parse(String(decoding: data, as: UTF8.self))
        return (json?["data"]?.array ?? []).compactMap { entry in
            entry["id"]?.string.map { AIModelInfo(id: $0, displayName: entry["display_name"]?.string) }
        }
    }
}
