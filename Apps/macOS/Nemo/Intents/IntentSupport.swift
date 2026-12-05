import AppIntents
import AppKit
import NemoAI
import NemoCore

/// An error Siri or Shortcuts shows as written.
struct NemoIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String

    init(_ message: String) { self.message = message }

    init(_ error: Error) { message = AIIntentError.message(for: error) }

    var localizedStringResource: LocalizedStringResource { LocalizedStringResource(stringLiteral: message) }
}

/// The model call behind the AI intents.
///
/// An intent runs with nobody at the approval sheet, so these are plain completions: the request carries no
/// tools, and the model can't read or change anything on the Mac. Only the text a user gave the intent
/// reaches the provider.
@MainActor
enum IntentAI {
    /// Answers `prompt` with the default model, or with `command`'s model when it has one.
    static func complete(prompt: String, system: String, command: AICommand? = nil) async throws -> String {
        let settings = AISettings.shared
        guard settings.isConfigured else { throw NemoIntentError(AIIntentError.noModelConfigured) }
        do {
            let ref = try command.map { command -> AIModelRef in
                let resolved = try settings.configuration.resolveModel(for: command)
                return AIModelRef(providerID: resolved.provider.id, modelID: resolved.model)
            }
            let (client, modelID, _) = try settings.client(for: ref)
            let request = ChatRequest(model: modelID, system: system, messages: [.user(prompt)])
            return try AIIntentSupport.answer(try await client.complete(request))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw NemoIntentError(error)
        }
    }

    /// Hands a `nemo://` link to the running app, which queues it until the launcher is ready.
    static func open(_ link: DeepLink) throws {
        guard let delegate = NSApp.delegate as? AppDelegate else {
            throw NemoIntentError("Nemo isn't ready yet. Try again in a moment.")
        }
        delegate.handle(url: link.url)
    }
}
