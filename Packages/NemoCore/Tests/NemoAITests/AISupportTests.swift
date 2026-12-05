import Foundation
import Testing
@testable import NemoAI

@Suite struct JSONValueTests {
    @Test func parsesAndSerializes() throws {
        let value = try #require(JSONValue.parse(#"{"a":[1,2.5,true,null,"x"],"b":{"c":"d"}}"#))
        #expect(value["a"]?[0]?.int == 1)
        #expect(value["a"]?[1]?.number == 2.5)
        #expect(value["a"]?[2]?.bool == true)
        #expect(value["a"]?[3] == .null)
        #expect(value["b"]?["c"]?.string == "d")
        #expect(JSONValue.parse(value.jsonString) == value)
    }

    @Test func intRejectsValuesThatDontFit() {
        #expect(JSONValue.number(2.9).int == 2)
        #expect(JSONValue.number(-2.9).int == -2)
        #expect(JSONValue.number(1e300).int == nil)
        #expect(JSONValue.number(-1e300).int == nil)
        #expect(JSONValue.number(.nan).int == nil)
        #expect(JSONValue.number(.infinity).int == nil)
        #expect(JSONValue.parse("1e999")?.int == nil)
    }

    @Test func booleansAreNotNumbers() {
        #expect(JSONValue.parse("true") == .bool(true))
        #expect(JSONValue.parse("1") == .number(1))
    }

    @Test func http_errorMessages() {
        #expect(HTTPErrorMessage.extract(from: Data(#"{"error":{"message":"Bad key"}}"#.utf8)) == "Bad key")
        #expect(HTTPErrorMessage.extract(from: Data("plain failure".utf8)) == "plain failure")
    }
}

@Suite struct ModelRefTests {
    @Test func storageKeyRoundTrip() {
        let ref = AIModelRef(providerID: "openrouter", modelID: "openai/gpt-5:free")
        #expect(AIModelRef(storageKey: ref.storageKey) == ref)
        #expect(AIModelRef(storageKey: "nomodel") == nil)
        #expect(AIModelRef(storageKey: "|x") == nil)
    }

    @Test func baseURLFallsBackToDefault() {
        #expect(AIProviderConfig(kind: .groq).resolvedBaseURL?.absoluteString == "https://api.groq.com/openai/v1")
        #expect(AIProviderConfig(kind: .openAICompatible).resolvedBaseURL == nil)
    }

    @Test func flattenerLabelsTurns() {
        let request = ChatRequest(model: "m", system: "Sys", messages: [.user("Hi"), .assistant("Hello"), .user("Bye")])
        let withSystem = TranscriptFlattener.prompt(for: request, includeSystem: true)
        #expect(withSystem.contains("Sys"))
        #expect(withSystem.hasSuffix("Bye"))
        #expect(!TranscriptFlattener.prompt(for: request, includeSystem: false).contains("Sys"))
        #expect(TranscriptFlattener.prompt(for: ChatRequest(model: "m", messages: [.user("Only")]), includeSystem: false) == "Only")
    }

    @Test func flattenerCarriesToolHistoryWhenAsked() {
        let call = AIToolCall(id: "c1", name: "notion_search", arguments: #"{"q":"plans"}"#)
        let request = ChatRequest(model: "m", messages: [.user("Find plans"), .assistant("", toolCalls: [call]),
                                                         .tool(String(repeating: "r", count: 5_000), callID: "c1"),
                                                         .assistant("Found it."), .user("More?")])
        let with = TranscriptFlattener.prompt(for: request, includeSystem: false, includeTools: true)
        #expect(with.contains(#"[Called notion_search with {"q":"plans"}]"#))
        #expect(with.contains("Tool result (notion_search):"))
        #expect(with.contains("…(truncated)"))
        let without = TranscriptFlattener.prompt(for: request, includeSystem: false)
        #expect(!without.contains("notion_search"))
        #expect(!without.contains("Assistant: \n"))
    }
}

@Suite struct PromptTemplateTests {
    @Test func rendersPlaceholders() {
        let template = PromptTemplate("Translate {selection} to {argument}. Again: {query}. {unknown} {clipboard}")
        let output = template.render(PromptContext(selection: "hola", argument: "English"))
        #expect(output == "Translate hola to English. Again: English. {unknown} {clipboard}")
    }

    @Test func placeholdersInFirstUseOrder() {
        let template = PromptTemplate("{clipboard} {selection} {clipboard} {browser-tab}")
        #expect(template.placeholders == [.clipboard, .selection, .browserTab])
        #expect(!template.needsArgument)
        #expect(PromptTemplate("Define {argument}").needsArgument)
    }

    @Test func builtInsAreUniqueAndValid() {
        let ids = AICommand.builtIns.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(Set(AICommand.builtIns.map(\.keyword)).count == ids.count)
        #expect(AICommand.builtIns.allSatisfy { $0.isBuiltIn && !$0.template.placeholders.isEmpty })
    }

    @Test func commandCodableRoundTrip() throws {
        let command = AICommand(name: "Tone", keyword: "tone", prompt: "Make {selection} friendly", output: .replace, onDeviceOnly: true)
        let decoded = try JSONDecoder().decode(AICommand.self, from: JSONEncoder().encode(command))
        #expect(decoded == command)
    }
}

@Suite struct ChatHistoryStoreTests {
    func makeStore() throws -> ChatHistoryStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("NemoAITests-\(UUID().uuidString)/chats.sqlite")
        return try ChatHistoryStore(url: url)
    }

    @Test func createsAppendsAndOrders() async throws {
        let store = try makeStore()
        let model = AIModelRef(providerID: "p", modelID: "m")
        let old = try await store.createChat(title: "Old", model: nil, now: Date(timeIntervalSince1970: 1))
        let new = try await store.createChat(title: "New", model: model, now: Date(timeIntervalSince1970: 2))
        #expect(try await store.chats().map(\.id) == [new.id, old.id])
        #expect(try await store.chat(id: new.id)?.model == model)

        var reply = ChatMessage.assistant("Hi there")
        reply.toolCalls = [AIToolCall(id: "c", name: "t", arguments: "{}")]
        try await store.append(.user("Hello", attachments: [pngAttachment]), to: old.id)
        try await store.append(reply, to: old.id)
        let messages = try await store.messages(in: old.id)
        #expect(messages.map(\.content) == ["Hello", "Hi there"])
        #expect(messages[0].attachments == [pngAttachment])
        #expect(messages[1].toolCalls == reply.toolCalls)
        #expect(try await store.chats().first?.id == old.id, "appending bumps the chat")
    }

    @Test func syncRewritesOnlyTheChangedTail() async throws {
        let store = try makeStore()
        let chat = try await store.createChat(id: "fixed", title: "Sync", model: nil)
        #expect(chat.id == "fixed")
        let question = ChatMessage.user("Q")
        let first = ChatMessage.assistant("A1")
        try await store.sync([question, first], to: chat.id)
        #expect(try await store.messages(in: chat.id).map(\.content) == ["Q", "A1"])

        let second = ChatMessage.assistant("A2")
        try await store.sync([question, second], to: chat.id)
        #expect(try await store.messages(in: chat.id).map(\.id) == [question.id, second.id])

        let followUp = ChatMessage.user("More")
        try await store.sync([question, second, followUp], to: chat.id)
        #expect(try await store.messages(in: chat.id).map(\.content) == ["Q", "A2", "More"])

        try await store.sync([], to: chat.id)
        #expect(try await store.messages(in: chat.id).isEmpty)
    }

    @Test func searchesTitlesAndContent() async throws {
        let store = try makeStore()
        let a = try await store.createChat(title: "Swift tips", model: nil)
        let b = try await store.createChat(title: "Dinner", model: nil)
        try await store.append(.user("Recipe with 100% butter"), to: b.id)
        #expect(try await store.search("swift").map(\.id) == [a.id])
        #expect(try await store.search("100%").map(\.id) == [b.id])
        #expect(try await store.search("_").isEmpty)
    }

    @Test func truncatesRenamesAndDeletes() async throws {
        let store = try makeStore()
        let chat = try await store.createChat(title: "T", model: nil)
        let first = ChatMessage.user("1"), second = ChatMessage.assistant("2"), third = ChatMessage.user("3")
        for message in [first, second, third] { try await store.append(message, to: chat.id) }
        try await store.truncate(chatID: chat.id, from: second.id)
        #expect(try await store.messages(in: chat.id).map(\.id) == [first.id])

        try await store.rename(chat.id, to: "Renamed")
        #expect(try await store.chat(id: chat.id)?.title == "Renamed")

        try await store.delete(chat.id)
        #expect(try await store.chat(id: chat.id) == nil)
        #expect(try await store.messages(in: chat.id).isEmpty)
    }

    @Test func titleFromPrompt() {
        #expect(ChatThread.title(for: "  First line\nSecond") == "First line")
        #expect(ChatThread.title(for: String(repeating: "a", count: 80)).count == 60)
    }
}

@Suite struct AIClientFactoryTests {
    @Test func requiresKeysForCloudProviders() {
        #expect(throws: AIError.missingAPIKey("OpenAI")) {
            _ = try AIClientFactory.make(config: AIProviderConfig(kind: .openAI), apiKey: "  ")
        }
    }

    @Test func buildsMatchingClients() throws {
        #expect(try AIClientFactory.make(config: AIProviderConfig(kind: .anthropic), apiKey: "k") is AnthropicClient)
        #expect(try AIClientFactory.make(config: AIProviderConfig(kind: .gemini), apiKey: "k") is GeminiClient)
        #expect(try AIClientFactory.make(config: AIProviderConfig(kind: .ollama), apiKey: nil) is OpenAICompatibleClient)
        #expect(try AIClientFactory.make(config: AIProviderConfig(kind: .appleOnDevice), apiKey: nil) is AppleOnDeviceClient)
    }

    @Test func customServerNeedsBaseURL() {
        #expect(throws: AIError.self) {
            _ = try AIClientFactory.make(config: AIProviderConfig(kind: .openAICompatible), apiKey: nil)
        }
    }

    @Test func supportsHTTPAndRejectsUnsupportedSchemes() throws {
        func make(_ url: String, key: String?) throws -> any AIClient {
            try AIClientFactory.make(config: AIProviderConfig(kind: .openAICompatible, baseURL: url), apiKey: key)
        }
        _ = try make("http://gpu-box.lan:8080/v1", key: "secret")
        #expect(throws: AIError.self) { _ = try make("file:///etc/passwd", key: nil) }
        #expect(throws: AIError.self) { _ = try make("ftp://example.com", key: nil) }
        _ = try make("https://gpu-box.lan/v1", key: "secret")
        _ = try make("http://localhost:1234/v1", key: "secret")
        _ = try make("http://127.0.0.1:1234/v1", key: "secret")
        _ = try make("http://[::1]:1234/v1", key: "secret")
        // A keyless server on the LAN (e.g. Ollama on another Mac) is fine.
        _ = try make("http://gpu-box.lan:11434/v1", key: nil)
    }

    @Test func copilotLoginCommandQuotesPath() {
        let command = CopilotCLI.loginCommand(executable: URL(fileURLWithPath: "/Users/a b/bin/copilot"))
        #expect(command == "'/Users/a b/bin/copilot' login")
    }
}
