import Foundation
import Testing
import NemoHermes

@Suite struct HermesTurnReducerTests {
    private func event(_ seq: Int, _ type: String, _ payload: HermesJSON) -> HermesJSON {
        .object(["session_id": .string("runtime"), "seq": .number(Double(seq)),
                 "type": .string(type), "payload": payload])
    }

    @Test func reasoningAvailableDoesNotDuplicateAnswer() {
        var reducer = HermesTurnReducer(sessionID: "runtime")
        reducer.apply(event(1, "reasoning.available", .object(["text": .string("answer")])) )
        #expect(reducer.reasoningAvailable && reducer.items.isEmpty)
    }

    @Test func toolGeneratingIsTransient() {
        var reducer = HermesTurnReducer(sessionID: "runtime")
        reducer.apply(event(1, "tool.generating", .object([:])))
        #expect(reducer.generatingTool)
        reducer.apply(event(2, "tool.start", .object(["name": .string("shell")])))
        #expect(!reducer.generatingTool)
    }

    @Test func sessionTitle() {
        var reducer = HermesTurnReducer(sessionID: "runtime", storedSessionID: "stored")
        reducer.apply(event(1, "session.title", .object(["title": .string("Hello"), "unknown": .bool(true)])))
        reducer.apply(event(2, "session.title", .object(["title": .string("")])))
        reducer.apply(event(3, "session.title", .object(["session_id": .string("other"), "title": .string("Wrong")])))
        #expect(reducer.title == "Hello")
    }

    @Test func sessionUpdatedKeepsOnlyKnownFields() {
        var reducer = HermesTurnReducer(sessionID: "runtime")
        reducer.apply(event(1, "session.updated", .object(["operation": .string("reasoning"),
            "effort": .string("high"), "unknown": .string("ignored")])))
        #expect(reducer.sessionUpdate?["operation"].text == "reasoning")
        #expect(reducer.sessionUpdate?["effort"].text == "high")
        #expect(reducer.sessionUpdate?["unknown"] == .null)
    }

    @Test func sessionInfoUpdatesAndSettlesTurn() {
        var reducer = HermesTurnReducer(sessionID: "runtime")
        reducer.apply(event(1, "session.info", .object(["running": .bool(true), "model": .string("model"),
            "provider": .string("provider"), "cwd": .string("/work"), "title": .string("Title"),
            "reasoning_effort": .string("high"), "reasoning_effort_wire": .string("wire-high"),
            "terminal_backend": .string("local"), "turn_started_at": .number(100), "unknown": .number(9)])))
        #expect(reducer.isRunning && reducer.model == "model" && reducer.provider == "provider")
        #expect(reducer.cwd == "/work" && reducer.title == "Title" && reducer.reasoningEffort == "high")
        #expect(reducer.terminalBackend == "local" && reducer.reasoningEffortWire == "wire-high")
        #expect(reducer.turnStartedAt == Date(timeIntervalSince1970: 100))
        reducer.apply(event(2, "reasoning.delta", .object(["text": .string("think")])))
        reducer.apply(event(3, "session.info", .object(["running": .bool(false)])))
        #expect(!reducer.isRunning && reducer.items[0].endedAt != nil && reducer.turnStartedAt == nil)
    }

    @Test func completionWaitsForHostIdleAndTracksPersistedRows() {
        var reducer = HermesTurnReducer(sessionID: "runtime")
        reducer.apply(event(1, "session.info", .object(["running": .bool(true)])))
        reducer.apply(event(2, "message.start", .object([:])))
        reducer.apply(event(3, "message.delta", .object(["text": .string("answer")])))
        reducer.apply(event(4, "message.complete", .object(["text": .string("answer"),
            "persisted_turn": .object(["complete": .bool(true), "user_row_id": .number(1),
                                        "final_assistant_row_id": .number(2)])])))
        #expect(reducer.isRunning)
        #expect(reducer.persistedTurns.first?.rowIDs == [1, 2])
        #expect(reducer.persistedTurns.first?.eventIDs == [reducer.items[0].id])
        reducer.apply(event(5, "session.info", .object(["running": .bool(false)])))
        #expect(!reducer.isRunning)
    }

    @Test func submittedTurnStaysRunningUntilStartedOrDefinitelyRejected() {
        var reducer = HermesTurnReducer(sessionID: "runtime")
        reducer.markSubmitted()
        reducer.apply(event(1, "session.info", .object(["running": .bool(false)])))
        #expect(reducer.isRunning)
        reducer.rejectSubmission()
        #expect(!reducer.isRunning)
        reducer.markSubmitted()
        reducer.apply(event(2, "message.start", .object([:])))
        reducer.rejectSubmission()
        #expect(reducer.isRunning)
    }

    @Test func toolCompletionUsesExplicitOutcomeWhenProvided() {
        var reducer = HermesTurnReducer(sessionID: "runtime")
        reducer.apply(event(1, "tool.start", .object(["tool_id": .string("one")])))
        reducer.apply(event(2, "tool.complete", .object(["tool_id": .string("one"), "is_error": .bool(true)])))
        reducer.apply(event(3, "tool.complete", .object(["tool_id": .string("two"), "is_error": .bool(false)])))
        guard case .tool(let failed) = reducer.items[0].kind, case .tool(let success) = reducer.items[1].kind else {
            Issue.record("Expected tools"); return
        }
        #expect(failed.state == .failed && success.state == .succeeded)
    }
    private func fixture() throws -> [HermesJSON] {
        let url = try #require(Bundle.module.url(forResource: "turn-events", withExtension: "json"))
        return try JSONDecoder().decode([HermesJSON].self, from: Data(contentsOf: url))
    }

    @Test func streamToolsRequestsAndReplay() throws {
        let frames = try fixture()
        var reducer = HermesTurnReducer(sessionID: "runtime")
        reducer.appendUser("Hi")
        for frame in frames { reducer.apply(frame) }
        let first = reducer.items
        for frame in frames { reducer.apply(frame) }
        #expect(reducer.items == first)
        #expect(reducer.items.count == 7)
        #expect(reducer.items[0].kind == .user("Hi"))
        #expect(reducer.items[1].kind == .reasoning("Thinking it through"))
        #expect(reducer.items[2].kind == .assistant("Hello there", streaming: false))
        guard case .tool(let tool) = reducer.items[3].kind else { Issue.record("Expected tool"); return }
        #expect(tool.toolID == "t1")
        #expect(tool.name == "terminal")
        #expect(tool.arguments["command"].text == "pwd")
        #expect(tool.argumentsSummary == #"{"command":"pwd"}"#)
        #expect(tool.output.text == "/workspace")
        #expect(tool.outputSummary == "/workspace")
        #expect(tool.state == .completed)
        guard case .approval(let approval) = reducer.items[4].kind else { Issue.record("Expected approval"); return }
        #expect(approval.id == "a1" && approval.generation == 3 && approval.settled)
        #expect(approval.payload["command"].text == "pwd")
        guard case .clarify(let clarify) = reducer.items[5].kind else { Issue.record("Expected clarification"); return }
        #expect(clarify.id == "c1" && !clarify.settled)
        #expect(clarify.payload["choices_offered"].list?.count == 2)
        #expect(reducer.items[6].kind == .turn(.interrupted))
        #expect(reducer.usage?.contextUsed == 20 && reducer.usage?.contextMax == 100)
        #expect(reducer.usage?.input == 12 && reducer.usage?.output == 8)
    }

    @Test func persistedToolOutcomesAndSnapshotRecovery() throws {
        var reducer = HermesTurnReducer(sessionID: "runtime")
        let values = try JSONDecoder().decode([HermesJSON].self, from: Data(#"""
        [{"session_id":"runtime","seq":1,"type":"message.start","payload":{}},
         {"session_id":"runtime","seq":2,"type":"message.delta","payload":{"text":"Hello"}},
         {"session_id":"runtime","seq":3,"type":"tool.start","payload":{"tool_id":"t1","name":"terminal"}},
         {"session_id":"runtime","seq":4,"type":"tool.complete","payload":{"tool_id":"t1","result":"failure"}}]
        """#.utf8))
        for value in values { reducer.apply(value) }
        let snapshot = try JSONDecoder().decode(HermesJSON.self, from: Data(#"{"running":true,"inflight":{"user":"Question","assistant":"Hello"}}"#.utf8))
        reducer.restoreInFlight(from: snapshot)
        reducer.restoreInFlight(from: snapshot)
        #expect(reducer.items[0].kind == .user("Question"))
        #expect(reducer.items.filter { $0.kind == .assistant("Hello", streaming: true) }.count == 1)
        let failed = try JSONDecoder().decode(HermesJSON.self, from: Data(#"{"tid":"t1","is_error":true}"#.utf8))
        reducer.reconcilePersistedTool(failed)
        reducer.reconcilePersistedTool(failed)
        guard case .tool(let tool) = reducer.items.last?.kind else { Issue.record("Expected tool"); return }
        #expect(tool.state == .failed)
        let success = try JSONDecoder().decode(HermesJSON.self, from: Data(#"{"tid":"t2","name":"terminal","snippet":"ok","is_error":false}"#.utf8))
        reducer.reconcilePersistedTool(success)
        guard case .tool(let other) = reducer.items.last?.kind else { Issue.record("Expected tool"); return }
        #expect(other.state == .succeeded && other.outputSummary == "ok")
    }

    @Test func overlappingSnapshotAndReplayDoNotDuplicateText() throws {
        var reducer = HermesTurnReducer(sessionID: "runtime")
        let frame = try JSONDecoder().decode(HermesJSON.self, from: Data(#"{"session_id":"runtime","seq":1,"type":"message.delta","payload":{"text":" world"}}"#.utf8))
        let snapshot = try JSONDecoder().decode(HermesJSON.self, from: Data(#"{"running":true,"inflight":{"user":"Hi","assistant":"Hello world"}}"#.utf8))
        reducer.apply(frame)
        reducer.restoreInFlight(from: snapshot)
        reducer.apply(frame)
        #expect(reducer.items.map(\.kind) == [.user("Hi"), .assistant("Hello world", streaming: true)])
    }

    @Test func runningToolsAndCompletionFallback() throws {
        let frames = try fixture()
        var reducer = HermesTurnReducer(sessionID: "runtime")
        for frame in frames.prefix(6) { reducer.apply(frame) }
        guard case .tool(let tool) = reducer.items.last?.kind else { Issue.record("Expected running tool"); return }
        #expect(tool.state == .running)
        let complete = try JSONDecoder().decode(HermesJSON.self, from: Data(#"{"session_id":"runtime","seq":7,"type":"message.complete","payload":{"text":"Final answer"}}"#.utf8))
        reducer.apply(complete)
        #expect(reducer.items.contains { $0.kind == .assistant("Final answer", streaming: false) })
        #expect(reducer.items.last?.kind == .turn(.finished))
    }

    @Test func ignoresOtherSessionsAndUnknownAndDoesNotDuplicateErrors() throws {
        var reducer = HermesTurnReducer(sessionID: "runtime")
        let frames = try JSONDecoder().decode([HermesJSON].self, from: Data(#"""
        [{"session_id":"other","seq":1,"type":"message.delta","payload":{"text":"wrong"}},
         {"session_id":"runtime","seq":1,"type":"future.event","payload":{}},
         {"session_id":"runtime","seq":2,"type":"error","payload":{"message":"Failed"}},
         {"session_id":"runtime","seq":3,"type":"message.complete","payload":{"status":"error"}}]
        """#.utf8))
        for frame in frames { reducer.apply(frame) }
        #expect(reducer.items.map(\.kind) == [.turn(.error("Failed"))])
    }

    @Test func failedPartialCompletionDoesNotRepeatStreamedText() throws {
        var reducer = HermesTurnReducer(sessionID: "runtime")
        let frames = try JSONDecoder().decode([HermesJSON].self, from: Data(#"""
        [{"session_id":"runtime","seq":1,"type":"message.start","payload":{}},
         {"session_id":"runtime","seq":2,"type":"message.delta","payload":{"text":"Part"}},
         {"session_id":"runtime","seq":3,"type":"error","payload":{"message":"Failed"}},
         {"session_id":"runtime","seq":4,"type":"message.complete","payload":{"status":"error","partial":true,"text":"Partial"}}]
        """#.utf8))
        for frame in frames { reducer.apply(frame) }
        #expect(reducer.items.map(\.kind) == [.assistant("Partial", streaming: false), .turn(.error("Failed"))])
    }

    @Test func pendingRestoreAndSettledOutcomesAreDeduplicated() {
        var reducer = HermesTurnReducer(sessionID: "runtime")
        let approval: HermesJSON = .object(["request_id": .string("a"), "command": .string("rm file")])
        reducer.restorePendingApprovals(.object(["approvals": .array([approval])]), generation: 3)
        reducer.restorePendingApprovals(.object(["approvals": .array([approval])]), generation: 3)
        #expect(reducer.items.count == 1)
        guard case .approval(let pending) = reducer.items[0].kind else { Issue.record("Expected approval"); return }
        #expect(pending.id == "a" && pending.generation == 3 && !pending.settled)
        reducer.settleRequest(id: "a", approval: true, outcome: "deny")
        reducer.settleRequest(id: "a", approval: true)
        guard case .approval(let settled) = reducer.items[0].kind else { Issue.record("Expected approval"); return }
        #expect(settled.settled && settled.outcome == "deny")
        reducer.settleRequest(id: "late", approval: true)
        reducer.restorePendingApprovals(.object(["approvals": .array([.object(["request_id": .string("late")])])]))
        #expect(reducer.items.count == 1)
    }

    @Test func clarificationLifecycleKeepsChosenAnswerWhenSettlementArrivesFirst() {
        var reducer = HermesTurnReducer(sessionID: "runtime")
        reducer.apply(event(1, "clarify.request", .object(["prompt_id": .string("c"), "question": .string("Which?"),
            "choices": .array([.string("A"), .string("B")]), "multi_select": .bool(true)])))
        reducer.apply(event(2, "clarify.settled", .object(["prompt_id": .string("c")])))
        reducer.settleRequest(id: "c", approval: false, outcome: "[\"A\",\"B\"]")
        guard case .clarify(let result) = reducer.items.first?.kind else { Issue.record("Expected clarification"); return }
        #expect(result.settled && result.outcome == "[\"A\",\"B\"]")
        #expect(result.payload["multi_select"].flag == true)
    }

    @Test func contextGaugeUsesUsageFieldsAndHandlesMissingAndOverflow() {
        var reducer = HermesTurnReducer(sessionID: "runtime")
        reducer.apply(event(1, "session.usage", .object(["usage": .object([
            "context_used": .number(125), "context_max": .number(1000), "input": .number(200), "output": .number(12)
        ])])))
        #expect(reducer.usage?.fraction == 0.125 && reducer.usage?.input == 200 && reducer.usage?.output == 12)
        reducer.apply(event(2, "session.usage", .object(["usage": .object(["context_used": .number(1200)])])))
        #expect(reducer.usage?.fraction == 1.2)
        reducer.apply(event(3, "session.usage", .object(["usage": .object(["context_max": .number(0)])])))
        #expect(reducer.usage?.fraction == nil)
        reducer.apply(event(4, "session.usage", .object(["context_length": .number(2000), "last_prompt_tokens": .number(500)])))
        #expect(reducer.usage?.fraction == 0.25)
        reducer.apply(event(5, "session.usage", .object(["context_length": .number(2000), "last_prompt_tokens": .number(0),
            "usage": .object(["context_used": .number(1000), "context_max": .number(2000)])])))
        #expect(reducer.usage?.fraction == 0.5)
    }
}
