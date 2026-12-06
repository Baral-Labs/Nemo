import Foundation
import Testing
import NemoHermes

@Suite struct HermesTurnReducerTests {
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
}
