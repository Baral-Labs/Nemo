import Foundation
import NemoAI

/// A request to save, forget or list memories, typed as a whole message ("remember that I'm vegetarian",
/// "forget my old address", "what do you know about me?"). Nemo handles these itself, so they work with
/// every model, including ones that can't call tools.
public enum MemoryCommand: Equatable, Sendable {
    case remember(String)
    case forget(String)
    case list

    /// Optional politeness before the command: "hey Nemo, can you please …".
    private static let lead = #"^(?:(?:hey|hi|ok|okay)\s*,?\s+)?(?:nemo\s*[,:]?\s+)?(?:please\s+)?(?:(?:can|could|would|will)\s+you\s+(?:please\s+)?)?"#
    private static let memory = #"(?:your\s+|my\s+|the\s+)?memory"#

    private static let rememberPatterns = [
        lead + #"(?:remember|memorize|memorise|keep\s+in\s+mind)(?:\s+that)?(?:\s+(?:this|the\s+following))?\s*[:,-]?\s+(?<x>.+)$"#,
        lead + #"(?:save|add|store|put|write)\s+(?:this\s+|that\s+)?(?:to|in|into)\s+"# + memory + #"(?:\s+that)?\s*[:,-]?\s+(?<x>.+)$"#,
        lead + #"(?:save|add|store|put|write)\s+(?:that\s+)?(?<x>.+?)\s+(?:to|in|into)\s+"# + memory + #"$"#,
    ]
    private static let forgetPatterns = [
        lead + #"(?:remove|delete|erase|drop)\s+(?:the\s+)?(?:memory\s+)?(?:about\s+|that\s+)?(?<x>.+?)\s+from\s+"# + memory + #"$"#,
        lead + #"(?:remove|delete|erase)\s+(?:the\s+|my\s+)?memory\s+(?:about|that|of|saying)\s+(?<x>.+)$"#,
        lead + #"forget(?:\s+(?:that|about))?\s*[:,-]?\s+(?<x>.+)$"#,
    ]
    private static let listPatterns = [
        lead + #"(?:tell\s+me\s+)?what\s+(?:do|did)\s+you\s+(?:know|remember)\s+about\s+me$"#,
        lead + #"(?:tell\s+me\s+)?what\s+(?:have\s+you|did\s+you|you've)\s+(?:saved|remembered|stored|memori[sz]ed)(?:\s+about\s+me)?$"#,
        lead + #"(?:show|list|display|view)\s+(?:me\s+)?(?:all\s+)?(?:of\s+)?(?:my\s+|your\s+|the\s+)?(?:saved\s+)?memor(?:y|ies)$"#,
        lead + #"what(?:'s|’s|\s+is)\s+in\s+(?:your|my|the)\s+memory$"#,
        lead + #"who\s+am\s+i$"#,
    ]

    /// Words after "remember" that start a question or a reminder rather than a fact.
    private static let notFacts = ["to ", "when ", "what ", "how ", "why ", "where ", "who ", "which ", "if ", "whether ",
                                   "the time ", "our ", "this conversation", "that conversation", "me "]
    /// Things "forget" can point at that aren't a memory ("forget it", "forget everything").
    private static let vagueTargets: Set<String> = ["it", "this", "that", "everything", "all", "all of it", "me",
                                                    "what i said", "about it", "everything about me", "all memories"]

    /// The command `message` is, if the whole message is one.
    public static func parse(_ message: String) -> MemoryCommand? {
        var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= MemoryStore.maxLength + 40, !text.contains("\n") else { return nil }
        let isQuestion = text.hasSuffix("?")
        while let last = text.last, ".!?".contains(last) { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)

        if listPatterns.contains(where: { matches($0, text) }) { return .list }
        guard !isQuestion, !text.contains("?") else { return nil }
        for pattern in rememberPatterns {
            guard let fact = capture(pattern, in: text) else { continue }
            let lower = fact.lowercased()
            if notFacts.contains(where: { lower.hasPrefix($0) }) || vagueTargets.contains(lower) { return nil }
            return .remember(sentence(fact))
        }
        // "Forget that, tell me about Paris" dismisses the last answer; it isn't about a memory.
        if matches(lead + #"forget\s+(?:it|that|this)\s*[,;].*"#, text) { return nil }
        for pattern in forgetPatterns {
            guard let target = capture(pattern, in: text) else { continue }
            let lower = target.lowercased()
            if vagueTargets.contains(lower) || lower.hasPrefix("to ") { return nil }
            return .forget(target)
        }
        return nil
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        (try? Regex(pattern).ignoresCase().wholeMatch(in: text)) != nil
    }

    private static func capture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? Regex(pattern).ignoresCase(),
              let match = try? regex.wholeMatch(in: text),
              let range = match["x"]?.range else { return nil }
        let value = text[range].trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\"“”'")))
        return value.isEmpty ? nil : value
    }

    /// `fact` with a capital first letter.
    private static func sentence(_ fact: String) -> String {
        fact.prefix(1).uppercased() + fact.dropFirst()
    }

    /// The tool this command maps to, with its arguments, so the transcript records it like any tool call.
    public var toolCall: (name: String, arguments: JSONValue) {
        switch self {
        case .remember(let text): (RememberTool.toolName, ["text": .string(text)])
        case .forget(let text): (ForgetTool.toolName, ["text": .string(text)])
        case .list: (ListMemoriesTool.toolName, [:])
        }
    }

    public struct Outcome: Equatable, Sendable {
        /// What the tool returned, for the transcript.
        public var result: String
        /// Nemo's reply to the user.
        public var reply: String
        public var isError: Bool
    }

    /// Runs the command against `store`.
    public func perform(on store: MemoryStore) -> Outcome {
        do {
            switch self {
            case .remember(let text):
                let (item, isNew) = try store.add(text, source: .user)
                return isNew
                    ? Outcome(result: "Saved: \(item.text)",
                              reply: "Got it. I'll remember that. Say “forget \(item.text)” to remove it.", isError: false)
                    : Outcome(result: "Already remembered: \(item.text)", reply: "I already remember that.", isError: false)
            case .forget(let text):
                // Typed commands run without approval, so only a clear match is deleted.
                let item = try store.delete(matching: text, fuzzy: false)
                return Outcome(result: "Forgot: \(item.text)", reply: "Done. I've forgotten “\(item.text)”.", isError: false)
            case .list:
                let items = store.all()
                let listing = ListMemoriesTool.listing(items)
                let reply = items.isEmpty
                    ? "I haven't saved anything about you yet. Say “remember that …” to tell me something, or "
                        + "let me learn from this Mac in Settings › AI › Personalization."
                    : "Here's what I remember about you:\n\n\(listing)\n\nAsk me to change or forget any of these, "
                        + "or edit them in Settings › AI › Memory."
                return Outcome(result: listing, reply: reply, isError: false)
            }
        } catch {
            let message = error.localizedDescription
            let reply: String
            switch error as? MemoryError {
            case .notFound?: reply = "I couldn't find a memory like that. Ask “what do you know about me?” to see them all."
            default: reply = message
            }
            return Outcome(result: "Error: \(message)", reply: reply, isError: true)
        }
    }
}
