import Foundation
import Testing
@testable import NemoAI

@Suite struct ChatTranscriptTests {
    private func call(_ id: String) -> AIToolCall { AIToolCall(id: id, name: "t", arguments: "{}") }

    @Test func closesCallsWithoutResults() {
        let messages: [ChatMessage] = [
            .user("hi"),
            .assistant("", toolCalls: [call("a"), call("b")]),
            .tool("A", callID: "a"),
        ]
        let closed = messages.closingUnansweredToolCalls()
        #expect(closed.map(\.role) == [.user, .assistant, .tool, .tool])
        #expect(closed[2].toolCallID == "a")
        #expect(closed[2].content == "A")
        #expect(closed[3].toolCallID == "b")
        #expect(closed[3].content == "Cancelled by the user.")
    }

    @Test func insertsResultsBeforeTheNextTurn() {
        let messages: [ChatMessage] = [
            .user("hi"),
            .assistant("", toolCalls: [call("a")]),
            .user("again"),
        ]
        let closed = messages.closingUnansweredToolCalls(with: "x")
        #expect(closed.map(\.role) == [.user, .assistant, .tool, .user])
        #expect(closed[2].toolCallID == "a")
    }

    @Test func leavesCompleteTranscriptsAlone() {
        let messages: [ChatMessage] = [
            .user("hi"),
            .assistant("", toolCalls: [call("a")]),
            .tool("A", callID: "a"),
            .assistant("done"),
        ]
        #expect(messages.closingUnansweredToolCalls().map(\.id) == messages.map(\.id))
    }

    @Test func flattensToolTurns() {
        let messages: [ChatMessage] = [
            .user("hi"),
            .assistant("Let me look.", toolCalls: [call("a")]),
            .tool("A", callID: "a"),
            .assistant("", toolCalls: [call("b")]),
            .tool("B", callID: "b"),
            .assistant("Found it."),
            .user("thanks"),
        ]
        let flat = messages.flattenedForChat()
        #expect(flat.map(\.role) == [.user, .assistant, .user])
        #expect(flat[1].content == "Let me look.\n\nFound it.")
        #expect(flat[1].toolCalls.isEmpty)
    }
}
