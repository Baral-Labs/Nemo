import AppIntents
import NemoAI

/// An AI command (built-in or the user's own) as an entity Shortcuts can pick.
struct AICommandEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Nemo AI Command"
    static let defaultQuery = AICommandQuery()

    let id: String

    @Property(title: "Name")
    var name: String

    @Property(title: "Keyword")
    var keyword: String

    private let symbolName: String

    init(_ command: AICommand) {
        id = command.id
        symbolName = command.symbolName
        name = command.name
        keyword = command.keyword
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: keyword.isEmpty ? nil : "\(keyword)",
            image: .init(systemName: symbolName)
        )
    }
}

struct AICommandQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [AICommandEntity] {
        await MainActor.run {
            let configuration = AISettings.shared.configuration
            return identifiers.compactMap { AIIntentSupport.command(withID: $0, in: configuration).map(AICommandEntity.init) }
        }
    }

    func suggestedEntities() async throws -> [AICommandEntity] {
        try await entities(matching: "")
    }

    func entities(matching string: String) async throws -> [AICommandEntity] {
        await MainActor.run {
            AIIntentSupport.commands(matching: string, in: AISettings.shared.configuration).map(AICommandEntity.init)
        }
    }
}

/// "Run Nemo AI Command": one of the user's AI commands on some text, returning the result.
struct RunAICommandIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Nemo AI Command"
    static let description = IntentDescription(
        "Runs one of your Nemo AI commands, such as Summarize or Translate, on some text and returns the result. Commands that read the frontmost browser tab can't run here.",
        categoryName: "AI",
        searchKeywords: ["AI", "summarize", "translate", "improve", "rewrite", "command"]
    )

    @Parameter(title: "Command", requestValueDialog: "Which AI command?")
    var command: AICommandEntity

    @Parameter(title: "Text", requestValueDialog: "What text should it work on?")
    var text: String

    @Parameter(title: "Option", description: "Extra detail some commands ask for, such as Translate's target language.")
    var option: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$command) on \(\.$text)") {
            \.$option
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let answer: String
        do {
            let configuration = AISettings.shared.configuration
            guard let resolved = AIIntentSupport.command(withID: command.id, in: configuration) else {
                throw AIIntentError.commandNotFound(command.name)
            }
            let prompt = try AIIntentSupport.prompt(for: resolved, text: text, option: option)
            answer = try await IntentAI.complete(prompt: prompt, system: AICommand.systemPrompt, command: resolved)
        } catch let error as NemoIntentError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw NemoIntentError(error)
        }
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}
