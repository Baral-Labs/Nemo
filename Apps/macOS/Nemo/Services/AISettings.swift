import Foundation
import Observation
import OSLog
import NemoAI
import NemoCore

/// The user's AI providers, default models and commands, saved to `AI/config.json`.
/// API keys are never stored here; they go through `AIKeyStore` into the Keychain.
@MainActor @Observable
final class AISettings {
    static let shared = AISettings()

    private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "AI")

    var configuration: AIConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            scheduleSave()
            // Only what the launcher shows; editing a prompt doesn't need the items re-indexed.
            if configuration.allCommands.map(\.searchItem) != oldValue.allCommands.map(\.searchItem) {
                onCommandsChanged?()
            }
        }
    }

    /// Called when the enabled AI commands change, so the launcher can re-publish its root items.
    @ObservationIgnored var onCommandsChanged: (() -> Void)?

    let keyStore = AIKeyStore()
    /// Incremented whenever Keychain credentials change so `@Observable` views recompute `isConfigured` / `hasKey`.
    private(set) var credentialsRevision = 0
    private let url: URL

    init(url: URL = AppPaths.aiConfiguration) {
        self.url = url
        if let data = try? Data(contentsOf: url),
           var decoded = try? JSONDecoder().decode(AIConfiguration.self, from: data) {
            var migrated = decoded.applyMemoryDefault(hasSavedMemories: !AgentServices.memory.all().isEmpty)
            for index in decoded.providers.indices {
                if decoded.providers[index].kind == .nousResearch,
                   decoded.providers[index].name == "Nous Research (Hermes)" {
                    decoded.providers[index].name = "Nous Research"
                    migrated = true
                }
            }
            configuration = decoded
            if migrated { save() }
        } else {
            configuration = Self.initialConfiguration()
        }
    }

    /// First-run providers: Apple's on-device model and any subscription CLIs that are installed.
    private static func initialConfiguration() -> AIConfiguration {
        var config = AIConfiguration()
        if AppleOnDevice.isAvailable {
            config.add(AIProviderConfig(id: "apple", kind: .appleOnDevice))
        }
        if CopilotCLI.locate() != nil {
            config.add(AIProviderConfig(id: "copilot", kind: .githubCopilot))
        }
        if ClaudeCLI.locate() != nil {
            config.add(AIProviderConfig(id: "claude-sub", kind: .claudeSubscription))
        }
        if CodexCLI.locate() != nil {
            config.add(AIProviderConfig(id: "openai-sub", kind: .openAISubscription))
        }
        return config
    }

    var isConfigured: Bool {
        _ = credentialsRevision
        guard let resolved = configuration.resolve() else { return false }
        return hasKey(for: resolved.provider)
    }

    /// A client for `ref` (or the default model) plus the model ID to send.
    func client(for ref: AIModelRef? = nil) throws -> (client: any AIClient, model: String, provider: AIProviderConfig) {
        guard let (provider, model) = configuration.resolve(ref) else {
            throw AIError.invalidConfiguration("Add an AI provider in Settings › AI.")
        }
        return (try AIClientFactory.make(config: provider, keyStore: keyStore), model, provider)
    }

    func fastClient() throws -> (client: any AIClient, model: String, provider: AIProviderConfig) {
        try client(for: configuration.fastModel)
    }

    func hasKey(for provider: AIProviderConfig) -> Bool {
        _ = credentialsRevision
        return !provider.kind.requiresAPIKey || keyStore.hasKey(for: provider.id)
    }

    @discardableResult
    func setAPIKey(_ key: String?, for providerID: String) -> Bool {
        let saved = keyStore.setKey(key, for: providerID)
        credentialsRevision &+= 1
        return saved
    }

    func clearCredentials(for providerID: String) {
        keyStore.setKey(nil, for: providerID)
        credentialsRevision &+= 1
    }

    @ObservationIgnored private var modelFetchAttempted: Set<String> = []
    private static let fetchedModelLimit = 12

    /// Fills in providers that have no models yet (Copilot, Ollama and LM Studio start empty) from their
    /// live lists, trying each provider once per launch. Returns whether any models were added.
    func fetchMissingModels() async -> Bool {
        let pending = configuration.providers.filter {
            $0.models.isEmpty && hasKey(for: $0) && !modelFetchAttempted.contains($0.id)
        }
        guard !pending.isEmpty else { return false }
        modelFetchAttempted.formUnion(pending.map(\.id))
        var added = false
        for provider in pending {
            do {
                let models = try await AIClientFactory.make(config: provider, keyStore: keyStore).listModels()
                guard !models.isEmpty,
                      let index = configuration.providers.firstIndex(where: { $0.id == provider.id }),
                      configuration.providers[index].models.isEmpty else { continue }
                if configuration.providers[index].usesRemoteAgent {
                    configuration.replaceModels(models.map(\.id), for: provider.id)
                } else {
                    configuration.providers[index].models = models.prefix(Self.fetchedModelLimit).map(\.id)
                }
                added = true
            } catch {
                Self.logger.info("Fetching \(provider.name, privacy: .public) models failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        return added
    }

    @ObservationIgnored private var pendingSave: Task<Void, Never>?

    /// Text fields change the configuration on every keystroke, so writes are coalesced.
    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes any pending change now (called when the app quits).
    func flush() {
        guard let pendingSave else { return }
        pendingSave.cancel()
        self.pendingSave = nil
        save()
    }

    private func save() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(configuration).write(to: url, options: .atomic)
        } catch {
            Self.logger.error("Saving AI settings failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
