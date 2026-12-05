import Foundation

/// Everything the user configures for AI except API keys, which live in the Keychain.
public struct AIConfiguration: Codable, Sendable, Hashable {
    public var providers: [AIProviderConfig]
    /// Model for chat and Quick AI.
    public var defaultModel: AIModelRef?
    /// Cheaper model for short tasks such as titles; falls back to the default model.
    public var fastModel: AIModelRef?
    /// User-defined AI commands; built-ins are added by `allCommands`.
    public var commands: [AICommand]
    /// Built-in command IDs the user turned off.
    public var disabledBuiltIns: Set<String>
    /// Lets chat and Quick AI call tools (act on the Mac) when the model supports them.
    public var toolsEnabled: Bool
    /// Lets the agent use, and offer to save, the facts in Memory. On by default.
    public var memoryEnabled: Bool
    /// Set once Memory's on-by-default change has been applied to a saved configuration, so the
    /// user's own later choice is never overridden again.
    public var memoryDefaultApplied: Bool
    /// Sends this Mac's region, units, clock, time zone and model with each request. Off until the user
    /// turns it on in Settings › AI › Personalization.
    public var shareMacContext: Bool

    public init(providers: [AIProviderConfig] = [], defaultModel: AIModelRef? = nil, fastModel: AIModelRef? = nil,
                commands: [AICommand] = [], disabledBuiltIns: Set<String> = [], toolsEnabled: Bool = true,
                memoryEnabled: Bool = true) {
        self.providers = providers
        self.defaultModel = defaultModel
        self.fastModel = fastModel
        self.commands = commands
        self.disabledBuiltIns = disabledBuiltIns
        self.toolsEnabled = toolsEnabled
        self.memoryEnabled = memoryEnabled
        self.memoryDefaultApplied = true
        self.shareMacContext = false
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        providers = try container.decodeIfPresent([AIProviderConfig].self, forKey: .providers) ?? []
        defaultModel = try container.decodeIfPresent(AIModelRef.self, forKey: .defaultModel)
        fastModel = try container.decodeIfPresent(AIModelRef.self, forKey: .fastModel)
        commands = try container.decodeIfPresent([AICommand].self, forKey: .commands) ?? []
        disabledBuiltIns = try container.decodeIfPresent(Set<String>.self, forKey: .disabledBuiltIns) ?? []
        toolsEnabled = try container.decodeIfPresent(Bool.self, forKey: .toolsEnabled) ?? true
        memoryDefaultApplied = try container.decodeIfPresent(Bool.self, forKey: .memoryDefaultApplied) ?? false
        memoryEnabled = try container.decodeIfPresent(Bool.self, forKey: .memoryEnabled) ?? true
        shareMacContext = try container.decodeIfPresent(Bool.self, forKey: .shareMacContext) ?? false
    }

    /// Applies Memory's on-by-default change once to a configuration saved before it. A stored `false` is usually the
    /// old default, so it's turned on, unless the user has saved memories: then they used Memory and chose to turn it
    /// off, and that choice is kept. Returns whether anything changed.
    @discardableResult
    public mutating func applyMemoryDefault(hasSavedMemories: Bool) -> Bool {
        guard !memoryDefaultApplied else { return false }
        memoryDefaultApplied = true
        if !hasSavedMemories { memoryEnabled = true }
        return true
    }

    public func provider(id: String) -> AIProviderConfig? {
        providers.first { $0.id == id }
    }

    /// Every configured model, in provider order.
    public var allModels: [AIModelRef] {
        providers.flatMap { provider in provider.models.map { AIModelRef(providerID: provider.id, modelID: $0) } }
    }

    /// `ref` if it still points at a configured provider, else the default model, else the first model.
    public func resolve(_ ref: AIModelRef? = nil) -> (provider: AIProviderConfig, model: String)? {
        for candidate in [ref, defaultModel].compactMap({ $0 }) {
            if let provider = provider(id: candidate.providerID) { return (provider, candidate.modelID) }
        }
        return allModels.first.flatMap { first in provider(id: first.providerID).map { ($0, first.modelID) } }
    }

    public func resolveFast() -> (provider: AIProviderConfig, model: String)? {
        resolve(fastModel)
    }

    public func displayName(for ref: AIModelRef) -> String {
        guard let provider = provider(id: ref.providerID) else { return ref.modelID }
        return "\(ref.modelID) · \(provider.name)"
    }

    /// Enabled built-ins followed by the user's commands.
    public var allCommands: [AICommand] {
        AICommand.builtIns.filter { !disabledBuiltIns.contains($0.id) } + commands
    }

    /// Adds `provider`, making its first model the default when none is set.
    public mutating func add(_ provider: AIProviderConfig) {
        providers.append(provider)
        if defaultModel == nil, let model = provider.models.first {
            defaultModel = AIModelRef(providerID: provider.id, modelID: model)
        }
    }

    /// Replaces a provider's authoritative model list and clears selections that no longer exist.
    public mutating func replaceModels(_ models: [String], for providerID: String) {
        guard let index = providers.firstIndex(where: { $0.id == providerID }) else { return }
        providers[index].models = models
        if let selected = defaultModel, selected.providerID == providerID,
           !models.contains(selected.modelID) {
            defaultModel = models.first.map { AIModelRef(providerID: providerID, modelID: $0) }
        }
        if let selected = fastModel, selected.providerID == providerID,
           !models.contains(selected.modelID) {
            fastModel = nil
        }
        for index in commands.indices {
            guard let selected = commands[index].model.flatMap(AIModelRef.init(storageKey:)),
                  selected.providerID == providerID,
                  !models.contains(selected.modelID) else {
                continue
            }
            commands[index].model = nil
        }
        if defaultModel == nil, let first = allModels.first {
            defaultModel = first
        }
    }

    /// Removes the provider and clears model choices that pointed at it.
    public mutating func removeProvider(id: String) {
        providers.removeAll { $0.id == id }
        if defaultModel?.providerID == id { defaultModel = nil }
        if fastModel?.providerID == id { fastModel = nil }
        for index in commands.indices where commands[index].model.flatMap(AIModelRef.init(storageKey:))?.providerID == id {
            commands[index].model = nil
        }
        if defaultModel == nil, let first = allModels.first { defaultModel = first }
    }
}
