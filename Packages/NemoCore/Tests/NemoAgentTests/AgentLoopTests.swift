import Foundation
import NemoAI
import Testing
@testable import NemoAgent

/// Replays one scripted event list per request and records the requests.
final class ScriptedClient: AIClient, @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [[AIStreamEvent]]
    private(set) var requests: [ChatRequest] = []

    init(_ steps: [[AIStreamEvent]]) { self.steps = steps }

    func stream(_ request: ChatRequest) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let events: [AIStreamEvent] = lock.withLock {
            requests.append(request)
            return steps.isEmpty ? [.text("done")] : steps.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish()
        }
    }

    func listModels() async throws -> [AIModelInfo] { [] }
}

struct EchoTool: AgentTool {
    var name = "echo"
    var title = "Echo"
    var description = "Echoes its input."
    var risk: ToolRisk = .read
    var untrustedOutput = false
    var fails = false

    func run(_ arguments: JSONValue) async throws -> String {
        if fails { throw ToolError("boom") }
        return "echo: \(arguments.optionalString("text") ?? "")"
    }
}

private func call(_ name: String, _ arguments: String = "{}", id: String = "c1") -> AIStreamEvent {
    .toolCall(AIToolCall(id: id, name: name, arguments: arguments))
}

/// Runs the loop, answering every approval prompt with `decision`.
private func collect(_ loop: AgentLoop, decision: ApprovalDecision = .allowOnce,
                     messages: [ChatMessage] = [.user("hi")]) async throws -> (messages: [ChatMessage], approvals: Int) {
    var transcript: [ChatMessage] = []
    var approvals = 0
    for try await event in loop.run(ChatRequest(model: "m", messages: messages)) {
        switch event {
        case .message(let message): transcript.append(message)
        case .approval(let request):
            approvals += 1
            request.resolve(decision)
        default: break
        }
    }
    return (transcript, approvals)
}

@Suite("Agent loop")
struct AgentLoopTests {
    @Test func plainAnswerEndsAfterOneStep() async throws {
        let client = ScriptedClient([[.text("Hel"), .text("lo")]])
        let loop = AgentLoop(client: client, registry: ToolRegistry([EchoTool()]), policy: ApprovalPolicy(url: nil))
        let result = try await collect(loop)
        #expect(result.messages.map(\.content) == ["Hello"])
        #expect(result.messages.map(\.role) == [.assistant])
        #expect(client.requests.count == 1)
        #expect(client.requests[0].tools.map(\.name) == ["echo"])
    }

    @Test func toolResultIsSentBack() async throws {
        let client = ScriptedClient([[call("echo", #"{"text":"x"}"#)], [.text("ok")]])
        let audit = AuditLog(url: nil)
        let loop = AgentLoop(client: client, registry: ToolRegistry([EchoTool()]), policy: ApprovalPolicy(url: nil), audit: audit)
        let result = try await collect(loop)
        #expect(result.approvals == 0)
        #expect(result.messages.count == 3)
        #expect(result.messages[1].content == "echo: x")
        #expect(result.messages[1].toolCallID == "c1")
        #expect(client.requests[1].messages.map(\.role) == [.user, .assistant, .tool])
        #expect(audit.entries().map(\.outcome) == [.automatic])
    }

    @Test func emptyArgumentsMeanEmptyObject() async throws {
        let client = ScriptedClient([[call("echo", "")], [.text("ok")]])
        let loop = AgentLoop(client: client, registry: ToolRegistry([EchoTool()]), policy: ApprovalPolicy(url: nil))
        let result = try await collect(loop)
        #expect(result.messages[1].content == "echo: ")
    }

    @Test func badCallsBecomeErrorResults() async throws {
        let client = ScriptedClient([[call("nope", id: "a"), call("echo", "[1]", id: "b"), call("fail", id: "c")], [.text("ok")]])
        let tools: [any AgentTool] = [EchoTool(), EchoTool(name: "fail", fails: true)]
        let loop = AgentLoop(client: client, registry: ToolRegistry(tools), policy: ApprovalPolicy(url: nil))
        let result = try await collect(loop)
        let contents = result.messages.filter { $0.role == .tool }.map(\.content)
        #expect(contents.count == 3)
        #expect(contents.allSatisfy { $0.hasPrefix("Error:") })
        #expect(contents[2].contains("boom"))
    }

    @Test func deniedWriteToolDoesNotRun() async throws {
        let client = ScriptedClient([[call("write", #"{"text":"x"}"#)], [.text("ok")]])
        let audit = AuditLog(url: nil)
        let loop = AgentLoop(client: client, registry: ToolRegistry([EchoTool(name: "write", risk: .write)]),
                             policy: ApprovalPolicy(url: nil), audit: audit)
        let result = try await collect(loop, decision: .deny)
        #expect(result.approvals == 1)
        #expect(result.messages[1].content.contains("declined"))
        #expect(audit.entries().map(\.outcome) == [.denied])
    }

    @Test func alwaysAllowSkipsLaterPrompts() async throws {
        let policy = ApprovalPolicy(url: nil)
        let tool = EchoTool(name: "write", risk: .write)
        let loop = AgentLoop(client: ScriptedClient([[call("write")], [call("write", id: "c2")], [.text("ok")]]),
                             registry: ToolRegistry([tool]), policy: policy)
        let result = try await collect(loop, decision: .allowAlways)
        #expect(result.approvals == 1)
        #expect(policy.alwaysAllowed == ["write"])
    }

    @Test func destructiveToolsAlwaysAsk() async throws {
        let policy = ApprovalPolicy(url: nil)
        let tool = EchoTool(name: "shell", risk: .destructive)
        policy.allowAlways(tool)
        #expect(policy.alwaysAllowed.isEmpty)
        let loop = AgentLoop(client: ScriptedClient([[call("shell")], [call("shell", id: "c2")], [.text("ok")]]),
                             registry: ToolRegistry([tool]), policy: policy)
        let result = try await collect(loop, decision: .allowAlways)
        #expect(result.approvals == 2)
    }

    @Test func untrustedOutputMakesAllowedToolsAskAgain() async throws {
        let policy = ApprovalPolicy(url: nil)
        let writer = EchoTool(name: "write", risk: .write)
        policy.allowAlways(writer)
        let reader = EchoTool(name: "clipboard", untrustedOutput: true)
        let registry = ToolRegistry([writer, reader])

        let clean = AgentLoop(client: ScriptedClient([[call("write")], [.text("ok")]]), registry: registry, policy: policy)
        #expect(try await collect(clean).approvals == 0)

        let tainted = AgentLoop(client: ScriptedClient([[call("clipboard")], [call("write", id: "c2")], [.text("ok")]]),
                                registry: registry, policy: policy)
        #expect(try await collect(tainted).approvals == 1)

        // Taint carries over from earlier turns of the transcript.
        let history: [ChatMessage] = [.user("hi"), .assistant("", toolCalls: [AIToolCall(id: "x", name: "clipboard", arguments: "{}")]),
                                      .tool("pasted", callID: "x"), .user("now write")]
        let resumed = AgentLoop(client: ScriptedClient([[call("write")], [.text("ok")]]), registry: registry, policy: policy)
        #expect(try await collect(resumed, messages: history).approvals == 1)
    }

    @Test func stopsAfterStepLimit() async throws {
        let client = ScriptedClient(Array(repeating: [call("echo")], count: 5))
        let loop = AgentLoop(client: client, registry: ToolRegistry([EchoTool()]), policy: ApprovalPolicy(url: nil), maxSteps: 3)
        await #expect(throws: AIError.self) { try await collect(loop) }
        #expect(client.requests.count == 3)
    }

    @Test func longResultsAreTruncated() async throws {
        struct Big: AgentTool {
            let name = "big", title = "Big", description = "", risk = ToolRisk.read
            func run(_ arguments: JSONValue) async throws -> String { String(repeating: "a", count: 100) }
        }
        let loop = AgentLoop(client: ScriptedClient([[call("big")], [.text("ok")]]), registry: ToolRegistry([Big()]),
                             policy: ApprovalPolicy(url: nil), maxResultLength: 10)
        let result = try await collect(loop)
        #expect(result.messages[1].content.hasPrefix("aaaaaaaaaa\n…"))
    }

    @Test func duplicateCallIDsAreMadeUnique() async throws {
        let client = ScriptedClient([[call("echo", id: ""), call("echo", id: "")], [.text("ok")]])
        let loop = AgentLoop(client: client, registry: ToolRegistry([EchoTool()]), policy: ApprovalPolicy(url: nil))
        let result = try await collect(loop)
        let ids = result.messages[0].toolCalls.map(\.id)
        #expect(Set(ids).count == 2)
        #expect(result.messages.filter { $0.role == .tool }.compactMap(\.toolCallID) == ids)
    }
}

/// A client that blocks on hosted tool calls, as Copilot does, and records how they were resolved.
final class HostedClient: AIClient, @unchecked Sendable {
    private let lock = NSLock()
    private let calls: [AIToolCall]
    private(set) var replies: [(String, Bool)] = []
    private(set) var requestCount = 0

    init(_ calls: [AIToolCall]) { self.calls = calls }

    func stream(_ request: ChatRequest) -> AsyncThrowingStream<AIStreamEvent, Error> {
        lock.withLock { requestCount += 1 }
        let calls = calls
        return AsyncThrowingStream { continuation in
            Task {
                continuation.yield(.text("Looking. "))
                for call in calls {
                    let reply: (String, Bool) = await withCheckedContinuation { done in
                        continuation.yield(.hostedToolCall(HostedToolCall(call: call) { done.resume(returning: ($0, $1)) }))
                    }
                    self.lock.withLock { self.replies.append(reply) }
                }
                continuation.yield(.text("Done."))
                continuation.finish()
            }
        }
    }

    func listModels() async throws -> [AIModelInfo] { [] }
}

@Suite("Agent loop with hosted tools")
struct HostedAgentLoopTests {
    @Test func hostedCallsRunInline() async throws {
        let client = HostedClient([AIToolCall(id: "h1", name: "echo", arguments: #"{"text":"x"}"#)])
        let loop = AgentLoop(client: client, registry: ToolRegistry([EchoTool()]), policy: ApprovalPolicy(url: nil))
        let result = try await collect(loop)
        #expect(client.requestCount == 1)
        #expect(client.replies.map(\.0) == ["echo: x"])
        #expect(client.replies.map(\.1) == [false])
        #expect(result.messages.map(\.role) == [.assistant, .tool, .assistant])
        #expect(result.messages[0].content == "Looking. ")
        #expect(result.messages[0].toolCalls.map(\.id) == ["h1"])
        #expect(result.messages[2].content == "Done.")
    }

    @Test func deniedHostedCallsReportAnError() async throws {
        let client = HostedClient([AIToolCall(id: "h1", name: "write", arguments: "{}")])
        let loop = AgentLoop(client: client, registry: ToolRegistry([EchoTool(name: "write", risk: .write)]),
                             policy: ApprovalPolicy(url: nil))
        let result = try await collect(loop, decision: .deny)
        #expect(result.approvals == 1)
        #expect(client.replies.first?.1 == true)
        #expect(client.replies.first?.0.contains("declined") == true)
    }
}

@Suite("Tool name repair")
struct ToolNameRepairTests {
    let registry = ToolRegistry([EchoTool(name: "notion_notion_search"), EchoTool(name: "notion_notion_fetch"),
                                 EchoTool(name: "granola_get_meetings"), EchoTool(name: "granola_get_meeting_transcript"),
                                 EchoTool(name: "search_files"), EchoTool(name: "linear_search"), EchoTool(name: "jira_search")])

    @Test func resolvesNearMisses() {
        #expect(registry.resolve("notion_notion_search")?.name == "notion_notion_search")
        #expect(registry.resolve("Notion-Notion-Search")?.name == "notion_notion_search")
        #expect(registry.resolve("notion_search")?.name == "notion_notion_search")
        #expect(registry.resolve("notion-fetch")?.name == "notion_notion_fetch")
    }

    @Test func refusesToGuessAmbiguousNames() {
        #expect(registry.resolve("search") == nil)
        #expect(registry.resolve("notion_notion_query") == nil)
        #expect(registry.resolve("") == nil)
    }

    @Test func suggestsRelatedTools() {
        let suggestions = registry.suggestions(for: "granola_get_meeting_notes")
        #expect(suggestions.prefix(2).contains("granola_get_meetings"))
        #expect(suggestions.contains("granola_get_meeting_transcript"))
        #expect(registry.suggestions(for: "zzz").isEmpty)
    }

    @Test func unknownToolErrorListsSuggestions() async throws {
        let client = ScriptedClient([[call("notion_notion_query")], [.text("ok")]])
        let loop = AgentLoop(client: client, registry: registry, policy: ApprovalPolicy(url: nil))
        let result = try await collect(loop)
        let error = result.messages.first { $0.role == .tool }?.content ?? ""
        #expect(error.contains("notion_notion_search"))
    }

    @Test func repairedCallsRun() async throws {
        let client = ScriptedClient([[call("notion_search", #"{"text":"q"}"#)], [.text("ok")]])
        let loop = AgentLoop(client: client, registry: registry, policy: ApprovalPolicy(url: nil))
        let result = try await collect(loop)
        #expect(result.messages[1].content == "echo: q")
        #expect(result.messages[0].toolCalls.first?.name == "notion_notion_search")
    }
}

@Suite("Agent persistence")
struct AgentPersistenceTests {
    @Test func approvalsPersist() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nemo-approvals-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        ApprovalPolicy(url: url).allowAlways(EchoTool(name: "write", risk: .write))
        #expect(ApprovalPolicy(url: url).alwaysAllowed == ["write"])
        ApprovalPolicy(url: url).revoke("write")
        #expect(ApprovalPolicy(url: url).alwaysAllowed.isEmpty)
    }

    @Test func auditLogAppendsAndRotates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nemo-audit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("audit.jsonl")
        let log = AuditLog(url: url, maxBytes: 300)
        for index in 0..<2 {
            log.record(.init(tool: "t\(index)", risk: .read, arguments: "{}", outcome: .automatic, result: "r"))
        }
        #expect(log.entries().map(\.tool) == ["t0", "t1"])
        for index in 2..<8 {
            log.record(.init(tool: "t\(index)", risk: .read, arguments: "{}", outcome: .automatic, result: "r"))
        }
        #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("1").path))
        #expect(log.entries().last?.tool == "t7")
    }
}

@Suite("Taint survives a narrowed tool set")
struct TaintTests {
    private var webTool: EchoTool {
        var tool = EchoTool()
        tool.name = "search_web"
        tool.untrustedOutput = true
        return tool
    }

    private var transcript: [ChatMessage] {
        [.user("hi"),
         .assistant("", toolCalls: [AIToolCall(id: "c1", name: "search_web", arguments: "{}")])]
    }

    private func loop(registry: ToolRegistry, knownTools: ToolRegistry? = nil) -> AgentLoop {
        AgentLoop(client: ScriptedClient([]), registry: registry, knownTools: knownTools,
                  policy: ApprovalPolicy(url: nil))
    }

    @Test("A web read taints the conversation")
    func taintsWhenOffered() {
        let full = ToolRegistry([webTool, EchoTool()])
        #expect(loop(registry: full).isTainted(transcript))
    }

    @Test("Turning web access off afterwards does not clear the taint")
    func taintSurvivesNarrowing() {
        let full = ToolRegistry([webTool, EchoTool()])
        let narrowed = full.excluding(["search_web"])
        #expect(loop(registry: narrowed, knownTools: full).isTainted(transcript))
    }

    @Test("A name that no longer resolves counts as untrusted")
    func unknownToolIsTainted() {
        let registry = ToolRegistry([EchoTool()])
        #expect(loop(registry: registry).isTainted(transcript))
    }

    @Test("Trusted tools alone leave the conversation clean")
    func trustedToolsAreNotTainted() {
        let registry = ToolRegistry([EchoTool()])
        let clean: [ChatMessage] = [.user("hi"),
                                    .assistant("", toolCalls: [AIToolCall(id: "c1", name: "echo", arguments: "{}")])]
        #expect(!loop(registry: registry).isTainted(clean))
    }
}
