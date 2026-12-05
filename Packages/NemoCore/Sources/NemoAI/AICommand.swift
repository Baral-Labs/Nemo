import Foundation
import NemoCore

/// Values a prompt template can pull in. Unknown or unset placeholders are left as written.
public struct PromptContext: Sendable, Hashable {
    public var selection: String?
    public var clipboard: String?
    public var argument: String?
    public var browserTab: String?
    public var date: Date

    public init(selection: String? = nil, clipboard: String? = nil, argument: String? = nil,
                browserTab: String? = nil, date: Date = Date()) {
        self.selection = selection
        self.clipboard = clipboard
        self.argument = argument
        self.browserTab = browserTab
        self.date = date
    }
}

public struct PromptTemplate: Sendable, Hashable {
    public enum Placeholder: String, CaseIterable, Sendable {
        case selection, clipboard, argument, query, browserTab = "browser-tab", date

        public var displayName: String {
            switch self {
            case .selection: "Selected text"
            case .clipboard: "Clipboard"
            case .argument, .query: "Typed argument"
            case .browserTab: "Frontmost browser tab"
            case .date: "Today's date"
            }
        }
    }

    public var text: String

    public init(_ text: String) {
        self.text = text
    }

    private static var pattern: Regex<(Substring, Substring)> { /\{([a-z\-]+)\}/ }

    /// Placeholders the template uses, in first-use order.
    public var placeholders: [Placeholder] {
        var seen: [Placeholder] = []
        for match in text.matches(of: Self.pattern) {
            if let placeholder = Placeholder(rawValue: String(match.output.1)), !seen.contains(placeholder) {
                seen.append(placeholder)
            }
        }
        return seen
    }

    public var needsArgument: Bool { placeholders.contains(.argument) || placeholders.contains(.query) }

    public func render(_ context: PromptContext) -> String {
        text.replacing(Self.pattern) { match in
            let name = String(match.output.1)
            let value: String? = switch Placeholder(rawValue: name) {
            case .selection: context.selection
            case .clipboard: context.clipboard
            case .argument, .query: context.argument
            case .browserTab: context.browserTab
            case .date: context.date.formatted(date: .complete, time: .omitted)
            case nil: nil
            }
            return value ?? String(match.output.0)
        }
    }
}

/// A reusable AI prompt, run from the launcher or a hotkey.
public struct AICommand: Codable, Sendable, Hashable, Identifiable {
    public enum Output: String, Codable, Sendable, CaseIterable {
        /// Stream the answer in the launcher.
        case show
        /// Replace the selected text in the frontmost app.
        case replace
        /// Paste the answer at the cursor.
        case paste
        /// Copy the answer to the clipboard.
        case copy

        public var displayName: String {
            switch self {
            case .show: "Show in Nemo"
            case .replace: "Replace selection"
            case .paste: "Paste at cursor"
            case .copy: "Copy to clipboard"
            }
        }
    }

    public var id: String
    public var name: String
    public var keyword: String
    public var prompt: String
    public var symbolName: String
    public var output: Output
    /// Model to use instead of the default (`AIModelRef.storageKey`).
    public var model: String?
    /// Refuse to run unless the chosen model runs on this device.
    public var onDeviceOnly: Bool
    public var isBuiltIn: Bool

    public init(id: String = UUID().uuidString, name: String, keyword: String, prompt: String,
                symbolName: String = "sparkles", output: Output = .show, model: String? = nil,
                onDeviceOnly: Bool = false, isBuiltIn: Bool = false) {
        self.id = id
        self.name = name
        self.keyword = keyword
        self.prompt = prompt
        self.symbolName = symbolName
        self.output = output
        self.model = model
        self.onDeviceOnly = onDeviceOnly
        self.isBuiltIn = isBuiltIn
    }

    public var template: PromptTemplate { PromptTemplate(prompt) }

    public static let systemPrompt = """
    You are Nemo's writing and reasoning assistant. Answer directly and concisely. \
    When asked to rewrite text, return only the rewritten text, with no preamble, quotes, or commentary.
    """

    public static let builtIns: [AICommand] = [
        AICommand(id: "builtin.summarize", name: "Summarize", keyword: "summarize",
                  prompt: "Summarize the following text in a few bullet points:\n\n{selection}",
                  symbolName: "text.redaction", isBuiltIn: true),
        AICommand(id: "builtin.improve", name: "Improve Writing", keyword: "improve",
                  prompt: "Improve the writing of the following text. Keep the meaning, language, and tone:\n\n{selection}",
                  symbolName: "wand.and.stars", output: .replace, isBuiltIn: true),
        AICommand(id: "builtin.grammar", name: "Fix Spelling and Grammar", keyword: "fix",
                  prompt: "Fix the spelling and grammar of the following text. Change nothing else:\n\n{selection}",
                  symbolName: "checkmark.circle", output: .replace, isBuiltIn: true),
        AICommand(id: "builtin.shorter", name: "Make Shorter", keyword: "shorter",
                  prompt: "Make the following text shorter while keeping its meaning:\n\n{selection}",
                  symbolName: "arrow.down.right.and.arrow.up.left", output: .replace, isBuiltIn: true),
        AICommand(id: "builtin.professional", name: "Professional Tone", keyword: "professional",
                  prompt: "Rewrite the following text in a professional tone:\n\n{selection}",
                  symbolName: "briefcase", output: .replace, isBuiltIn: true),
        AICommand(id: "builtin.translate", name: "Translate", keyword: "translate",
                  prompt: "Translate the following text to {argument}:\n\n{selection}",
                  symbolName: "character.bubble", isBuiltIn: true),
        AICommand(id: "builtin.explain-code", name: "Explain Code", keyword: "explain code",
                  prompt: "Explain what this code does, step by step:\n\n```\n{selection}\n```",
                  symbolName: "curlybraces", isBuiltIn: true),
        AICommand(id: "builtin.explain-simply", name: "Explain Simply", keyword: "eli5",
                  prompt: "Explain the following in simple terms:\n\n{selection}",
                  symbolName: "lightbulb", isBuiltIn: true),
        AICommand(id: "builtin.define", name: "Define Word", keyword: "define",
                  prompt: "Define \"{argument}\" briefly, with its pronunciation and one example sentence.",
                  symbolName: "book", isBuiltIn: true),
    ]
}

extension PromptTemplate {
    public var needsSelection: Bool { placeholders.contains(.selection) }
    public var needsClipboard: Bool { placeholders.contains(.clipboard) }
    public var needsBrowserTab: Bool { placeholders.contains(.browserTab) }

    /// Placeholders the template uses that `context` has no (non-blank) value for. `{date}` is always available.
    public func missing(in context: PromptContext) -> [Placeholder] {
        placeholders.filter { placeholder in
            let value: String? = switch placeholder {
            case .selection: context.selection
            case .clipboard: context.clipboard
            case .argument, .query: context.argument
            case .browserTab: context.browserTab
            case .date: "date"
            }
            return value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
        }
    }
}

extension AICommand {
    /// Prefix of the launcher command ID (`SearchTarget.command`) that runs an AI command.
    public static let commandPrefix = "aicommand:"

    public var commandID: String { Self.commandPrefix + id }

    /// The AI command ID inside a launcher command ID, or `nil` for other commands.
    public static func id(fromCommandID commandID: String) -> String? {
        guard commandID.hasPrefix(commandPrefix) else { return nil }
        let id = String(commandID.dropFirst(commandPrefix.count))
        return id.isEmpty ? nil : id
    }

    /// The launcher's root item for this command.
    public var searchItem: SearchItem {
        SearchItem(stableKey: commandID, title: name, subtitle: "AI Command",
                   subtype: .extensionCommand, keywords: [keyword, "ai"].filter { !$0.isEmpty },
                   target: .command(id: commandID), symbolName: symbolName)
    }

    /// An editable copy of this command (used to customize a built-in).
    public func duplicate() -> AICommand {
        AICommand(name: "\(name) Copy", keyword: keyword, prompt: prompt, symbolName: symbolName,
                  output: output, model: model, onDeviceOnly: onDeviceOnly)
    }
}

extension AIProviderConfig {
    /// Prompts never leave this Mac: Apple's on-device model, or a server on a loopback address.
    public var runsOnThisMac: Bool {
        if kind.isOnDevice { return true }
        guard kind != .githubCopilot, let url = resolvedBaseURL else { return false }
        return Self.isLoopback(url)
    }
}

extension AIConfiguration {
    /// The provider and model `command` runs on. Throws when none is configured, or when the command is
    /// on-device only and the resolved provider would send the prompt off this Mac.
    public func resolveModel(for command: AICommand) throws -> (provider: AIProviderConfig, model: String) {
        guard let resolved = resolve(command.model.flatMap(AIModelRef.init(storageKey:))) else {
            throw AIError.invalidConfiguration("Add an AI provider in Settings › AI.")
        }
        if command.onDeviceOnly, !resolved.provider.runsOnThisMac {
            throw AIError.invalidConfiguration(
                "“\(command.name)” only runs on-device, but \(resolved.provider.name) isn't. Pick a local model for it in Settings › AI.")
        }
        return resolved
    }
}
