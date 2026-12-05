import Foundation
import Testing
@testable import NemoAI

/// Records the outgoing request and replays canned response lines.
final class MockTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    let responseLines: [String]
    let responseData: Data

    init(lines: [String] = [], data: Data = Data()) {
        responseLines = lines
        responseData = data
    }

    var lastRequest: URLRequest? { lock.withLock { recorded.last } }

    var lastBody: JSONValue? {
        lastRequest?.httpBody.flatMap { JSONValue.parse(String(decoding: $0, as: UTF8.self)) }
    }

    func lines(for request: URLRequest) async throws -> AsyncThrowingStream<String, Error> {
        lock.withLock { recorded.append(request) }
        let lines = responseLines
        return AsyncThrowingStream { continuation in
            for line in lines { continuation.yield(line) }
            continuation.finish()
        }
    }

    func data(for request: URLRequest) async throws -> Data {
        lock.withLock { recorded.append(request) }
        return responseData
    }
}

func collect(_ client: any AIClient, _ request: ChatRequest) async throws -> [AIStreamEvent] {
    var events: [AIStreamEvent] = []
    for try await event in client.stream(request) { events.append(event) }
    return events
}

func text(of events: [AIStreamEvent]) -> String {
    events.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined()
}

let pngAttachment = AIAttachment(kind: .image, name: "dot.png", mimeType: "image/png", data: Data([1, 2, 3]))

@Suite struct OpenAICompatibleTests {
    @Test func requestBodyAndHeaders() async throws {
        let transport = MockTransport(lines: ["data: [DONE]"])
        let client = OpenAICompatibleClient(baseURL: URL(string: "https://api.openai.com/v1")!, apiKey: "sk-test",
                                            kind: .openAI, transport: transport)
        let request = ChatRequest(model: "gpt-5", system: "Be brief.", messages: [
            .user("Hi", attachments: [pngAttachment]),
        ], temperature: 0.2, maxTokens: 100)
        _ = try await collect(client, request)

        let urlRequest = try #require(transport.lastRequest)
        #expect(urlRequest.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(urlRequest.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        let body = try #require(transport.lastBody)
        #expect(body["model"]?.string == "gpt-5")
        #expect(body["stream"]?.bool == true)
        #expect(body["max_completion_tokens"]?.int == 100)
        #expect(body["stream_options"]?["include_usage"]?.bool == true)
        #expect(body["messages"]?[0]?["role"]?.string == "system")
        #expect(body["messages"]?[0]?["content"]?.string == "Be brief.")
        let parts = try #require(body["messages"]?[1]?["content"]?.array)
        #expect(parts[0]["text"]?.string == "Hi")
        #expect(parts[1]["image_url"]?["url"]?.string == "data:image/png;base64,AQID")
    }

    @Test func localServersUseMaxTokensAndNoAuth() async throws {
        let transport = MockTransport(lines: ["data: [DONE]"])
        let client = OpenAICompatibleClient(baseURL: URL(string: "http://localhost:11434/v1")!, apiKey: nil,
                                            kind: .ollama, transport: transport)
        _ = try await collect(client, ChatRequest(model: "llama3", messages: [.user("Hi")], maxTokens: 50))
        #expect(transport.lastRequest?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(transport.lastBody?["max_tokens"]?.int == 50)
        #expect(transport.lastBody?["stream_options"] == nil)
    }

    @Test func hermesGatewayUsesOpenAICompatibleChatWithNoLocalTools() async throws {
        let transport = MockTransport(lines: [
            "event: hermes.tool.progress",
            #"data: {"tool":"web_search","status":"started"}"#,
            #"data: {"choices":[{"delta":{"content":"Hermes replied"}}]}"#,
            "data: [DONE]",
        ])
        let client = OpenAICompatibleClient(
            baseURL: URL(string: "https://sheru.example/v1")!,
            apiKey: "gateway-key",
            kind: .hermesAgent,
            transport: transport
        )
        let events = try await collect(client, ChatRequest(model: "hermes-agent", messages: [.user("Hello")]))

        #expect(text(of: events) == "Hermes replied")
        #expect(transport.lastRequest?.url?.absoluteString == "https://sheru.example/v1/chat/completions")
        #expect(transport.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer gateway-key")
        #expect(transport.lastBody?["model"]?.string == "hermes-agent")
        #expect(transport.lastBody?["tools"] == nil)
        #expect(transport.lastBody?["stream_options"] == nil)
    }

    @Test func hermesAPIKeyAndNonStreamingFallback() async throws {
        let transport = MockTransport(lines: [
            #"{"choices":[{"message":{"role":"assistant","content":"Gateway replied"}}]}"#
        ])
        let client = OpenAICompatibleClient(
            baseURL: URL(string: "https://sheru.example/v1")!,
            apiKey: "gateway-key",
            kind: .hermesAgent,
            transport: transport
        )

        let events = try await collect(client, ChatRequest(model: "hermes-agent", messages: [.user("Hello")]))

        #expect(text(of: events) == "Gateway replied")
        #expect(transport.lastRequest?.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(transport.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer gateway-key")
        #expect(transport.lastRequest?.httpShouldHandleCookies == false)
    }

    @Test func hermesAPIKeyOnlyForModelsAndChat() async throws {
        let transport = MockTransport(
            lines: [
                #"data: {"choices":[{"delta":{"content":"ok"}}]}"#,
                "data: [DONE]",
            ],
            data: Data(#"{"data":[{"id":"gateway-model"}]}"#.utf8)
        )
        let client = try AIClientFactory.make(
            config: AIProviderConfig(kind: .hermesAgent, baseURL: "https://gateway.example/v1"),
            apiKey: " gateway-key ",
            transport: transport
        )
        let models = try await client.listModels()
        #expect(models.map(\.id) == ["gateway-model"])
        #expect(transport.lastRequest?.url?.path == "/v1/models")
        #expect(transport.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer gateway-key")
        #expect(transport.lastRequest?.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(transport.lastRequest?.httpShouldHandleCookies == false)

        let events = try await collect(client, ChatRequest(model: models[0].id, messages: [.user("Hi")]))
        #expect(text(of: events) == "ok")
        #expect(transport.lastRequest?.url?.path == "/v1/chat/completions")
        #expect(transport.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer gateway-key")
        #expect(transport.lastRequest?.value(forHTTPHeaderField: "Cookie") == nil)
    }

    @Test func connectionTestDiscoversModelAndChecksChat() async throws {
        let transport = MockTransport(
            lines: [#"data: {"choices":[{"delta":{"content":"ok"}}]}"#, "data: [DONE]"],
            data: Data(#"{"data":[{"id":"hermes-agent"}]}"#.utf8)
        )
        let client = OpenAICompatibleClient(baseURL: URL(string: "https://gateway.example/v1")!,
                                            apiKey: "key", kind: .hermesAgent, transport: transport)
        let result = try await client.testConnection(model: nil)
        #expect(result.discoveredModels?.map(\.id) == ["hermes-agent"])
        #expect(result.reply == "ok")
        #expect(transport.lastBody?["model"]?.string == "hermes-agent")
    }

    @Test func connectionTestReportsDiscoveryAndEmptyResponseFailures() async throws {
        let emptyModels = OpenAICompatibleClient(baseURL: URL(string: "https://gateway.example/v1")!,
                                                 apiKey: "key", transport: MockTransport(data: Data(#"{"data":[]}"#.utf8)))
        await #expect(throws: AIError.self) { _ = try await emptyModels.testConnection(model: nil) }
        let emptyReply = OpenAICompatibleClient(baseURL: URL(string: "https://gateway.example/v1")!,
                                                apiKey: "key", transport: MockTransport(lines: ["data: [DONE]"]))
        await #expect(throws: AIError.self) { _ = try await emptyReply.testConnection(model: "known-model") }
    }

    @Test func parsesMultiLineNonStreamingJSONCompletionAndError() async throws {
        let prettyLines = [
            "{",
            #"  "choices": [{"#,
            #"    "message": {"role": "assistant", "reasoning_content": "Checked", "content": "Pretty reply"},"#,
            #"    "finish_reason": "stop""#,
            "  }],",
            #"  "usage": {"prompt_tokens": 7, "completion_tokens": 3}"#,
            "}",
        ]
        let client = OpenAICompatibleClient(
            baseURL: URL(string: "https://sheru.example/v1")!,
            apiKey: "k",
            kind: .hermesAgent,
            transport: MockTransport(lines: prettyLines)
        )
        let events = try await collect(client, ChatRequest(model: "hermes-agent", messages: [.user("Hi")]))
        #expect(text(of: events) == "Pretty reply")
        #expect(events.contains(.reasoning("Checked")))
        #expect(events.contains(.usage(AIUsage(inputTokens: 7, outputTokens: 3))))
        #expect(events.last == .done(stopReason: "stop"))

        let errorLines = [
            "{",
            #"  "error": {"message": "Gateway busy"}"#,
            "}",
        ]
        let failingClient = OpenAICompatibleClient(
            baseURL: URL(string: "https://sheru.example/v1")!,
            apiKey: "k",
            kind: .hermesAgent,
            transport: MockTransport(lines: errorLines)
        )
        await #expect(throws: AIError.provider("Gateway busy")) {
            _ = try await collect(failingClient, ChatRequest(model: "hermes-agent", messages: [.user("Hi")]))
        }
    }

    @Test func sseReasoningDoesNotSuppressMessageContentFallback() async throws {
        let transport = MockTransport(lines: [
            #"data: {"choices":[{"delta":{"reasoning_content":"Plan"},"message":{"content":"Final answer"}}]}"#,
            "data: [DONE]",
        ])
        let client = OpenAICompatibleClient(baseURL: URL(string: "https://x.test/v1")!, apiKey: "k", transport: transport)
        let events = try await collect(client, ChatRequest(model: "m", messages: [.user("Hi")]))
        #expect(events.contains(.reasoning("Plan")))
        #expect(text(of: events) == "Final answer")
    }

    @Test func streamsTextReasoningUsageAndToolCalls() async throws {
        let transport = MockTransport(lines: [
            #"data: {"choices":[{"delta":{"role":"assistant","reasoning_content":"Thinking"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"Hello"}}]}"#,
            #"data: {"choices":[{"delta":{"content":", world"}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","function":{"name":"weather","arguments":"{\"ci"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"ty\":\"Oslo\"}"}}]}}]}"#,
            #"data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#,
            #"data: {"choices":[],"usage":{"prompt_tokens":10,"completion_tokens":5}}"#,
            "data: [DONE]",
        ])
        let client = OpenAICompatibleClient(baseURL: URL(string: "https://x.test/v1")!, apiKey: "k", kind: .openAI, transport: transport)
        let events = try await collect(client, ChatRequest(model: "m", messages: [.user("Hi")]))
        #expect(text(of: events) == "Hello, world")
        #expect(events.contains(.reasoning("Thinking")))
        #expect(events.contains(.toolCall(AIToolCall(id: "call_1", name: "weather", arguments: #"{"city":"Oslo"}"#))))
        #expect(events.contains(.usage(AIUsage(inputTokens: 10, outputTokens: 5))))
        #expect(events.last == .done(stopReason: "tool_calls"))
    }

    @Test func toolMessagesRoundTrip() {
        var assistant = ChatMessage.assistant("")
        assistant.toolCalls = [AIToolCall(id: "c1", name: "weather", arguments: "{}")]
        let request = ChatRequest(model: "m", messages: [
            .user("Weather?"), assistant, ChatMessage(role: .tool, content: "Sunny", toolCallID: "c1"),
        ])
        let messages = OpenAICompatibleClient.messages(for: request)
        #expect(messages[1]["content"] is NSNull)
        #expect((messages[1]["tool_calls"] as? [[String: Any]])?.first?["id"] as? String == "c1")
        #expect(messages[2]["role"] as? String == "tool")
        #expect(messages[2]["tool_call_id"] as? String == "c1")
    }

    @Test func errorEventThrows() async {
        let transport = MockTransport(lines: [#"data: {"error":{"message":"Rate limited"}}"#])
        let client = OpenAICompatibleClient(baseURL: URL(string: "https://x.test/v1")!, apiKey: "k", transport: transport)
        await #expect(throws: AIError.provider("Rate limited")) {
            _ = try await collect(client, ChatRequest(model: "m", messages: [.user("Hi")]))
        }
    }

    @Test func parsesModelList() {
        let data = Data(#"{"data":[{"id":"gpt-5"},{"id":"gpt-5-mini"}]}"#.utf8)
        #expect(OpenAICompatibleClient.parseModels(data).map(\.id) == ["gpt-5", "gpt-5-mini"])
    }
}

@Suite struct AnthropicTests {
    @Test func requestBody() async throws {
        let transport = MockTransport(lines: [])
        let client = AnthropicClient(apiKey: "ant", transport: transport)
        _ = try await collect(client, ChatRequest(model: "claude", system: "Sys", messages: [
            .user("One"), .user("Two", attachments: [pngAttachment]), .assistant("Ok"),
        ]))
        let request = try #require(transport.lastRequest)
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "ant")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        let body = try #require(transport.lastBody)
        #expect(body["system"]?.string == "Sys")
        #expect(body["max_tokens"]?.int == 8192)
        let messages = try #require(body["messages"]?.array)
        #expect(messages.count == 2, "consecutive user messages merge")
        let blocks = try #require(messages[0]["content"]?.array)
        #expect(blocks.map { $0["type"]?.string } == ["text", "image", "text"], "images precede the text of their message")
        #expect(blocks[1]["source"]?["data"]?.string == "AQID")
        #expect(messages[1]["content"]?.string == "Ok")
    }

    @Test func toolResultsBecomeUserBlocks() {
        var assistant = ChatMessage.assistant("Checking")
        assistant.toolCalls = [AIToolCall(id: "t1", name: "weather", arguments: #"{"city":"Oslo"}"#)]
        let messages = AnthropicClient.messages(for: ChatRequest(model: "m", messages: [
            .user("Weather?"), assistant, ChatMessage(role: .tool, content: "Sunny", toolCallID: "t1"),
        ]))
        let toolUse = (messages[1]["content"] as? [[String: Any]])?.last
        #expect(toolUse?["type"] as? String == "tool_use")
        #expect((toolUse?["input"] as? [String: Any])?["city"] as? String == "Oslo")
        #expect(messages[2]["role"] as? String == "user")
        let result = (messages[2]["content"] as? [[String: Any]])?.first
        #expect(result?["type"] as? String == "tool_result")
        #expect(result?["tool_use_id"] as? String == "t1")
    }

    @Test func streamsEvents() async throws {
        let transport = MockTransport(lines: [
            "event: message_start",
            #"data: {"type":"message_start","message":{"usage":{"input_tokens":12,"output_tokens":1}}}"#,
            "event: content_block_start",
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Hmm"}}"#,
            #"data: {"type":"content_block_stop","index":0}"#,
            #"data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Hi "}}"#,
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"there"}}"#,
            #"data: {"type":"content_block_stop","index":1}"#,
            #"data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"tu_1","name":"weather","input":{}}}"#,
            #"data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"city\":"}}"#,
            #"data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"\"Oslo\"}"}}"#,
            #"data: {"type":"content_block_stop","index":2}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":20}}"#,
            #"data: {"type":"message_stop"}"#,
        ])
        let events = try await collect(AnthropicClient(apiKey: "k", transport: transport), ChatRequest(model: "m", messages: [.user("Hi")]))
        #expect(text(of: events) == "Hi there")
        #expect(events.contains(.reasoning("Hmm")))
        #expect(events.contains(.toolCall(AIToolCall(id: "tu_1", name: "weather", arguments: #"{"city":"Oslo"}"#))))
        #expect(events.contains(.usage(AIUsage(inputTokens: 12, outputTokens: 20))))
        #expect(events.last == .done(stopReason: "tool_use"))
    }

    @Test func errorEventThrows() async {
        let transport = MockTransport(lines: [#"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#])
        await #expect(throws: AIError.provider("Overloaded")) {
            _ = try await collect(AnthropicClient(apiKey: "k", transport: transport), ChatRequest(model: "m", messages: [.user("Hi")]))
        }
    }
}

@Suite struct GeminiTests {
    @Test func requestBody() async throws {
        let transport = MockTransport(lines: [])
        let client = GeminiClient(apiKey: "g", transport: transport)
        _ = try await collect(client, ChatRequest(model: "gemini-2.5-flash", system: "Sys", messages: [
            .user("Hi", attachments: [pngAttachment]), .assistant("Hello"),
        ], tools: [AIToolDefinition(name: "weather", description: "Weather")], temperature: 0.5))
        let request = try #require(transport.lastRequest)
        #expect(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "g")
        let body = try #require(transport.lastBody)
        #expect(body["systemInstruction"]?["parts"]?[0]?["text"]?.string == "Sys")
        #expect(body["generationConfig"]?["temperature"]?.number == 0.5)
        #expect(body["tools"]?[0]?["functionDeclarations"]?[0]?["name"]?.string == "weather")
        let contents = try #require(body["contents"]?.array)
        #expect(contents.map { $0["role"]?.string } == ["user", "model"])
        #expect(contents[0]["parts"]?[1]?["inline_data"]?["data"]?.string == "AQID")
    }

    @Test func functionResponsesUseToolName() {
        var assistant = ChatMessage.assistant("")
        assistant.toolCalls = [AIToolCall(id: "c1", name: "weather", arguments: "{}")]
        let contents = GeminiClient.contents(for: ChatRequest(model: "m", messages: [
            .user("Weather?"), assistant, ChatMessage(role: .tool, content: "Sunny", toolCallID: "c1"),
        ]))
        let response = ((contents[2]["parts"] as? [[String: Any]])?.first?["functionResponse"]) as? [String: Any]
        #expect(response?["name"] as? String == "weather")
        #expect((response?["response"] as? [String: Any])?["result"] as? String == "Sunny")
    }

    @Test func thoughtSignaturesRoundTrip() async throws {
        let transport = MockTransport(lines: [
            #"data: {"candidates":[{"content":{"role":"model","parts":[{"functionCall":{"name":"weather","args":{}},"thoughtSignature":"sig=="}]},"finishReason":"STOP"}]}"#,
        ])
        let events = try await collect(GeminiClient(apiKey: "k", transport: transport), ChatRequest(model: "m", messages: [.user("Hi")]))
        let call = try #require(events.compactMap { if case .toolCall(let call) = $0 { call } else { nil } }.first)
        #expect(call.signature == "sig==")
        let contents = GeminiClient.contents(for: ChatRequest(model: "m", messages: [.user("Hi"), .assistant("", toolCalls: [call])]))
        #expect((contents[1]["parts"] as? [[String: Any]])?.first?["thoughtSignature"] as? String == "sig==")
    }

    @Test func streamsEvents() async throws {
        let transport = MockTransport(lines: [
            #"data: {"candidates":[{"content":{"role":"model","parts":[{"text":"Pondering","thought":true}]}}]}"#,
            #"data: {"candidates":[{"content":{"role":"model","parts":[{"text":"Hello"}]}}]}"#,
            #"data: {"candidates":[{"content":{"role":"model","parts":[{"functionCall":{"name":"weather","args":{"city":"Oslo"}}}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":3,"candidatesTokenCount":4}}"#,
        ])
        let events = try await collect(GeminiClient(apiKey: "k", transport: transport), ChatRequest(model: "m", messages: [.user("Hi")]))
        #expect(text(of: events) == "Hello")
        #expect(events.contains(.reasoning("Pondering")))
        #expect(events.contains(.toolCall(AIToolCall(id: "call_1", name: "weather", arguments: #"{"city":"Oslo"}"#))))
        #expect(events.contains(.usage(AIUsage(inputTokens: 3, outputTokens: 4))))
        #expect(events.contains(.done(stopReason: "STOP")))
    }

    @Test func parsesModelList() {
        let data = Data(#"{"models":[{"name":"models/gemini-2.5-pro","displayName":"Gemini 2.5 Pro","supportedGenerationMethods":["generateContent"]},{"name":"models/embedding-001","supportedGenerationMethods":["embedContent"]}]}"#.utf8)
        let models = GeminiClient.parseModels(data)
        #expect(models.map(\.id) == ["gemini-2.5-pro"])
        #expect(models.first?.displayName == "Gemini 2.5 Pro")
    }
}

@Suite struct CopilotACPTests {
    @Test func mapsUpdatesToEvents() {
        #expect(CopilotACPClient.event(for: ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "Hi"]]) == .text("Hi"))
        #expect(CopilotACPClient.event(for: ["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "Hm"]]) == .reasoning("Hm"))
        #expect(CopilotACPClient.event(for: ["sessionUpdate": "tool_call", "title": "x"]) == nil)
    }

    @Test func parsesModels() {
        let result: JSONValue = ["sessionId": "s", "models": ["availableModels": [
            ["modelId": "gpt-5", "name": "GPT-5"], ["modelId": "claude-sonnet-4.5", "name": "Claude Sonnet 4.5"],
        ]]]
        #expect(CopilotACPClient.parseModels(result).map(\.id) == ["gpt-5", "claude-sonnet-4.5"])
    }

    @Test func promptIncludesSystemAndImagesWhenSupported() {
        let request = ChatRequest(model: "m", system: "Sys", messages: [.user("Look", attachments: [pngAttachment])])
        let blocks = CopilotACPClient.promptBlocks(for: request, supportsImages: true).array ?? []
        #expect(blocks.count == 2)
        #expect(blocks[0]["text"]?.string?.contains("<instructions>\nSys\n</instructions>") == true)
        #expect(blocks[1]["type"]?.string == "image")
        #expect(CopilotACPClient.promptBlocks(for: request, supportsImages: false).array?.count == 1)
    }

    @Test func authErrorsBecomeNotSignedIn() {
        let error = CopilotACPClient.mapError(ACPConnection.RPCError(code: -32000, message: "Authentication required"))
        guard case AIError.notSignedIn = error else { Issue.record("expected notSignedIn, got \(error)"); return }
    }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    static func setHandler(_ newHandler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?) {
        lock.withLock { handler = newHandler }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let current = Self.lock.withLock { Self.handler }
        guard let current else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (response, data) = try current(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite(.serialized) struct HermesAPITransportTests {
    private func stubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }

    @Test func hermesAPIKeyDashboardRedirectExplainsAPIServerSetup() async {
        defer { StubURLProtocol.setHandler(nil) }
        StubURLProtocol.setHandler { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer gateway-key")
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 302, httpVersion: nil,
                headerFields: ["Location": "/login?next=%2Fv1%2Fmodels"]
            )!
            return (response, Data())
        }
        let session = stubSession()
        defer { session.finishTasksAndInvalidate() }
        let client = OpenAICompatibleClient(
            baseURL: URL(string: "https://gateway.example/v1")!,
            apiKey: "gateway-key",
            kind: .hermesAgent,
            transport: URLSessionTransport(session: session)
        )
        do {
            _ = try await client.listModels()
            Issue.record("Expected API-server configuration error")
        } catch AIError.invalidConfiguration(let message) {
            #expect(message.contains("API_SERVER_KEY"))
            #expect(message.contains("8642"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func rejectLoginRedirectDistinguishesHTMLProxyErrorsFromLoginPages() throws {
        let loginURL = URL(string: "https://sheru.example/login")!
        let apiURL = URL(string: "https://sheru.example/v1/models")!

        let loginResponse = HTTPURLResponse(url: loginURL, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!
        #expect(throws: AIError.self) {
            try URLSessionTransport.rejectLoginRedirect(response: loginResponse)
        }

        let html200 = HTTPURLResponse(url: apiURL, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html; charset=utf-8"])!
        #expect(throws: AIError.self) {
            try URLSessionTransport.rejectLoginRedirect(response: html200)
        }

        // 502/503 HTML proxy error pages must pass through so the caller reports AIError.http(status:).
        let html502 = HTTPURLResponse(url: apiURL, statusCode: 502, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!
        #expect(throws: Never.self) {
            try URLSessionTransport.rejectLoginRedirect(response: html502)
        }

        let html404 = HTTPURLResponse(url: apiURL, statusCode: 404, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!
        #expect(throws: Never.self) {
            try URLSessionTransport.rejectLoginRedirect(response: html404)
        }
    }
}
