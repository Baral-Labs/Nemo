import Foundation

extension Array where Element == ChatMessage {
    /// Adds a result for every tool call that has none, so the transcript is valid to send again
    /// (providers reject a tool call without its result, which happens when a run is stopped midway).
    public func closingUnansweredToolCalls(with result: String = "Cancelled by the user.") -> [ChatMessage] {
        var output: [ChatMessage] = []
        output.reserveCapacity(count)
        var index = startIndex
        while index < endIndex {
            let message = self[index]
            output.append(message)
            index += 1
            guard message.role == .assistant, !message.toolCalls.isEmpty else { continue }
            // Results belong right after their call: copy the ones present, then add the missing ones.
            var answered = Set<String>()
            while index < endIndex, self[index].role == .tool {
                if let id = self[index].toolCallID { answered.insert(id) }
                output.append(self[index])
                index += 1
            }
            for call in message.toolCalls where !answered.contains(call.id) {
                output.append(.tool(result, callID: call.id))
            }
        }
        return output
    }

    /// The transcript without tool turns, for models that can't use tools: tool results are dropped,
    /// tool calls are removed from assistant turns, and the assistant text around them is joined.
    public func flattenedForChat() -> [ChatMessage] {
        var output: [ChatMessage] = []
        for message in self {
            switch message.role {
            case .tool:
                continue
            case .assistant:
                var message = message
                message.toolCalls = []
                let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                if let last = output.last, last.role == .assistant {
                    output[output.count - 1].content = last.content + "\n\n" + text
                } else {
                    message.content = text
                    output.append(message)
                }
            default:
                output.append(message)
            }
        }
        return output
    }
}
