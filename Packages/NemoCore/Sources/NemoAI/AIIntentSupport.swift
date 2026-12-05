import Foundation

/// Why an App Intent (Siri, Shortcuts, Spotlight) couldn't produce an answer. The messages are shown to the user.
public enum AIIntentError: LocalizedError, Sendable, Equatable {
    case noModelConfigured
    case emptyPrompt
    case commandNotFound(String)
    case needsInput(command: String)
    case needsOption(command: String)
    case unsupportedContext(command: String, source: String)
    case emptyAnswer

    public var errorDescription: String? {
        switch self {
        case .noModelConfigured:
            "No AI model is set up. Add a provider in Nemo › Settings › AI, then try again."
        case .emptyPrompt:
            "Type something to ask."
        case .commandNotFound(let name):
            "Nemo has no AI command called “\(name)”. It may have been renamed, disabled or deleted in Settings › AI."
        case .needsInput(let command):
            "“\(command)” needs some text to work on. Pass it as the input."
        case .needsOption(let command):
            "“\(command)” needs an extra option (for example the target language). Fill in the Option field."
        case .unsupportedContext(let command, let source):
            "“\(command)” uses \(source), which isn't available when it runs from Shortcuts or Siri. Run it from the launcher instead."
        case .emptyAnswer:
            "The model returned no answer."
        }
    }

    /// The text to show for any error thrown while answering: ours and the providers' say what to do next.
    public static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

/// Pure logic behind Nemo's App Intents: finding AI commands, and turning intent parameters into a prompt.
public enum AIIntentSupport {
    /// The system prompt for "Ask Nemo". The answer is read aloud or shown as a snippet, so plain text.
    public static let askSystemPrompt = """
    You are Nemo, a Mac assistant answering a request from Siri or Shortcuts. Lead with the answer and keep it \
    short. Reply in plain text without Markdown formatting.
    """

    /// `question` trimmed, or an error when it's blank.
    public static func question(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIIntentError.emptyPrompt }
        return trimmed
    }

    /// The enabled command with `id`, among `configuration.allCommands`.
    public static func command(withID id: String, in configuration: AIConfiguration) -> AICommand? {
        configuration.allCommands.first { $0.id == id }
    }

    /// The command named `name` (ignoring case and spacing), else the one with that keyword, else `nil`.
    public static func command(named name: String, in configuration: AIConfiguration) -> AICommand? {
        let wanted = normalized(name)
        guard !wanted.isEmpty else { return nil }
        let commands = configuration.allCommands
        return commands.first { normalized($0.name) == wanted } ?? commands.first { normalized($0.keyword) == wanted }
    }

    /// Commands for the entity query: all of them for a blank `search`, otherwise those whose
    /// name or keyword contains it, with names that start with it first.
    public static func commands(matching search: String, in configuration: AIConfiguration) -> [AICommand] {
        let needle = normalized(search)
        let all = configuration.allCommands
        guard !needle.isEmpty else { return all }
        let matches = all.filter { normalized($0.name).contains(needle) || normalized($0.keyword).contains(needle) }
        return matches.filter { normalized($0.name).hasPrefix(needle) }
            + matches.filter { !normalized($0.name).hasPrefix(needle) }
    }

    /// Context for running `command` from an intent. `text` is what the command works on (the selection,
    /// the clipboard or the typed argument, whichever its prompt uses); `option` fills `{argument}` when the
    /// prompt also uses the selection or clipboard (Translate's language).
    public static func context(for command: AICommand, text: String, option: String? = nil, date: Date = Date()) -> PromptContext {
        let template = command.template
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let option = option?.trimmingCharacters(in: .whitespacesAndNewlines)
        var context = PromptContext(date: date)
        if template.needsSelection { context.selection = text }
        if template.needsClipboard { context.clipboard = text }
        if template.needsArgument {
            let argument = option?.isEmpty == false ? option : (template.needsSelection || template.needsClipboard ? nil : text)
            context.argument = argument
        }
        return context
    }

    /// The prompt for running `command` on `text`, or the reason it can't run from an intent.
    public static func prompt(for command: AICommand, text: String, option: String? = nil, date: Date = Date()) throws -> String {
        let context = context(for: command, text: text, option: option, date: date)
        let template = command.template
        if template.needsBrowserTab {
            throw AIIntentError.unsupportedContext(command: command.name, source: "the frontmost browser tab")
        }
        if let missing = template.missing(in: context).first {
            switch missing {
            case .argument, .query:
                if context.selection != nil || context.clipboard != nil { throw AIIntentError.needsOption(command: command.name) }
                throw AIIntentError.needsInput(command: command.name)
            default:
                throw AIIntentError.needsInput(command: command.name)
            }
        }
        return template.render(context)
    }

    /// `answer` trimmed, or an error when the model said nothing.
    public static func answer(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIIntentError.emptyAnswer }
        return trimmed
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
