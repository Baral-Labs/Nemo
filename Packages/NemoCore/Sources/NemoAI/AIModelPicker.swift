import Foundation
import NemoCore

/// `/model` in Quick AI: lists the configured models so the default can be switched from the launcher.
public enum AIModelPicker {
    /// What to type in Quick AI (with a trailing space, ready for a filter).
    public static let query = "/model "
    public static let rootItemKey = "ai.switchModel"

    /// The filter typed after `/model` (or `/models`), or `nil` when `query` isn't a model command.
    public static func filter(in query: String) -> String? {
        let trimmed = query.drop { $0.isWhitespace }
        let lowered = trimmed.lowercased()
        for command in ["/models", "/model"] where lowered.hasPrefix(command) {
            let rest = trimmed.dropFirst(command.count)
            guard rest.isEmpty || rest.first?.isWhitespace == true else { continue }
            return rest.trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    /// Models whose display name contains every word of `filter`, in configuration order.
    public static func models(in configuration: AIConfiguration, matching filter: String) -> [AIModelRef] {
        let words = filter.lowercased().split(whereSeparator: \.isWhitespace)
        return configuration.allModels.filter { ref in
            let name = configuration.displayName(for: ref).lowercased()
            return words.allSatisfy { name.contains($0) }
        }
    }

    /// Root command that opens the picker in Quick AI.
    public static var rootItem: SearchItem {
        SearchItem(stableKey: rootItemKey, title: "Switch AI Model", subtitle: "AI", subtype: .systemCommand,
                   keywords: ["model", "change model", "default model", "llm", "gpt", "claude", "gemini", "ollama"],
                   target: .scope(id: SearchScope.ai.id, query: query), symbolName: "cpu")
    }
}
