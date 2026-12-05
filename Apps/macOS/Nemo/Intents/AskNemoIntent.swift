import AppIntents
import NemoAI

/// "Ask Nemo": one question to the user's default AI model, answered as text.
struct AskNemoIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Nemo"
    static let description = IntentDescription(
        "Asks your default Nemo AI model a question and returns the answer. It answers from the model alone and never uses tools or touches your Mac.",
        categoryName: "AI",
        searchKeywords: ["AI", "question", "assistant", "chat"]
    )

    @Parameter(title: "Question", requestValueDialog: "What would you like to ask Nemo?")
    var prompt: String

    static var parameterSummary: some ParameterSummary {
        Summary("Ask Nemo \(\.$prompt)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let answer: String
        do {
            let question = try AIIntentSupport.question(prompt)
            answer = try await IntentAI.complete(prompt: question, system: AIIntentSupport.askSystemPrompt)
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
