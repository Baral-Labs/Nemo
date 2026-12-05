import Foundation
import Testing
@testable import NemoAI

@Suite struct AIConfigurationTests {
    private func sample() -> AIConfiguration {
        var config = AIConfiguration()
        config.add(AIProviderConfig(id: "a", kind: .openAI, models: ["gpt-x", "gpt-mini"]))
        config.add(AIProviderConfig(id: "b", kind: .anthropic, models: ["claude-x"]))
        return config
    }

    @Test func firstProviderBecomesDefault() {
        let config = sample()
        #expect(config.defaultModel == AIModelRef(providerID: "a", modelID: "gpt-x"))
        #expect(config.allModels.count == 3)
    }

    @Test func resolvesPreferredThenDefault() throws {
        var config = sample()
        let preferred = try #require(config.resolve(AIModelRef(providerID: "b", modelID: "claude-x")))
        #expect(preferred.provider.id == "b")
        let fallback = try #require(config.resolve(AIModelRef(providerID: "gone", modelID: "m")))
        #expect(fallback.provider.id == "a" && fallback.model == "gpt-x")
        #expect(config.resolveFast()?.model == "gpt-x")
        config.fastModel = AIModelRef(providerID: "a", modelID: "gpt-mini")
        #expect(config.resolveFast()?.model == "gpt-mini")
    }

    @Test func removingProviderClearsReferences() {
        var config = sample()
        config.fastModel = AIModelRef(providerID: "a", modelID: "gpt-mini")
        config.commands = [AICommand(name: "X", keyword: "x", prompt: "p", model: "a|gpt-x")]
        config.removeProvider(id: "a")
        #expect(config.defaultModel == AIModelRef(providerID: "b", modelID: "claude-x"))
        #expect(config.fastModel == nil)
        #expect(config.commands[0].model == nil)
    }

    @Test func toolSupportByProvider() {
        #expect(AIProviderKind.openAI.supportsTools && AIProviderKind.anthropic.supportsTools && AIProviderKind.ollama.supportsTools)
        #expect(AIProviderKind.appleOnDevice.supportsTools && AIProviderKind.githubCopilot.supportsTools)
        #expect(!AIProviderKind.hermesAgent.supportsTools)
    }

    @Test func remoteAgentGatewaysDoNotUseNemoTools() {
        let hermes = AIProviderConfig(kind: .hermesAgent)
        #expect(hermes.usesRemoteAgent)
        #expect(!hermes.supportsLocalTools)
        #expect(!hermes.runsScheduledTasks)
        #expect(hermes.models.isEmpty)

        let custom = AIProviderConfig(
            kind: .openAICompatible,
            baseURL: "https://agent.example/v1",
            runsAgentRemotely: true
        )
        #expect(custom.usesRemoteAgent)
        #expect(!custom.supportsLocalTools)

        let ordinary = AIProviderConfig(kind: .openAI)
        #expect(!ordinary.usesRemoteAgent && ordinary.supportsLocalTools)
    }

    @Test func replacingGatewayModelsClearsStaleSelections() {
        var config = AIConfiguration()
        let provider = AIProviderConfig(
            id: "hermes",
            kind: .hermesAgent,
            models: ["old-model"]
        )
        config.add(provider)
        config.fastModel = AIModelRef(providerID: "hermes", modelID: "old-model")
        config.commands = [AICommand(
            name: "Gateway",
            keyword: "gateway",
            prompt: "test",
            model: "hermes|old-model"
        )]

        config.replaceModels(["hermes-agent"], for: "hermes")

        #expect(config.defaultModel == AIModelRef(providerID: "hermes", modelID: "hermes-agent"))
        #expect(config.fastModel == nil)
        #expect(config.commands[0].model == nil)
    }

    @Test func hermesGatewayRootUsesV1() {
        let root = AIProviderConfig(
            kind: .hermesAgent,
            baseURL: "https://sheru.example"
        )
        let multiSlash = AIProviderConfig(
            kind: .hermesAgent,
            baseURL: "https://sheru.example///"
        )
        let versioned = AIProviderConfig(
            kind: .hermesAgent,
            baseURL: "https://sheru.example/v1/"
        )

        #expect(root.resolvedBaseURL?.absoluteString == "https://sheru.example/v1")
        #expect(multiSlash.resolvedBaseURL?.absoluteString == "https://sheru.example/v1")
        #expect(versioned.resolvedBaseURL?.absoluteString == "https://sheru.example/v1")
    }

    @Test func hermesRequiresAPIServerKey() {
        let config = AIProviderConfig(kind: .hermesAgent)
        for key in [nil, "", "   "] as [String?] {
            #expect(throws: AIError.missingAPIKey(config.name)) {
                _ = try AIClientFactory.make(config: config, apiKey: key)
            }
        }
    }

    @Test func clientFactoryAllowsHermesKeyOverRemoteHTTP() {
        let insecure = AIProviderConfig(
            kind: .hermesAgent,
            baseURL: "http://sheru.example/v1"
        )
        #expect(throws: Never.self) {
            _ = try AIClientFactory.make(config: insecure, apiKey: "gateway-key")
        }

        let loopback = AIProviderConfig(
            kind: .hermesAgent,
            baseURL: "http://127.0.0.1:8080/v1"
        )
        #expect(throws: Never.self) {
            _ = try AIClientFactory.make(config: loopback, apiKey: "gateway-key")
        }
    }

    @Test func existingProviderConfigsDefaultToLocalAgentLoop() throws {
        let data = Data(#"{"id":"legacy","kind":"openAICompatible","name":"Gateway","baseURL":"https://agent.example/v1","models":["agent"]}"#.utf8)
        let provider = try JSONDecoder().decode(AIProviderConfig.self, from: data)
        #expect(!provider.usesRemoteAgent && provider.supportsLocalTools)
    }

    @Test func emptyConfigurationResolvesNothing() {
        #expect(AIConfiguration().resolve() == nil)
    }

    @Test func decodesPartialJSONAndRoundTrips() throws {
        let partial = try JSONDecoder().decode(AIConfiguration.self, from: Data(#"{"providers":[]}"#.utf8))
        #expect(partial.commands.isEmpty && partial.disabledBuiltIns.isEmpty)
        #expect(partial.toolsEnabled)
        #expect(partial.memoryEnabled)
        var config = sample()
        config.disabledBuiltIns = ["builtin.summarize"]
        config.toolsEnabled = false
        config.memoryEnabled = true
        let decoded = try JSONDecoder().decode(AIConfiguration.self, from: JSONEncoder().encode(config))
        #expect(decoded == config)
        #expect(!decoded.allCommands.contains { $0.id == "builtin.summarize" })
    }

    @Test func memoryIsOnByDefaultAndMigratesOnce() throws {
        #expect(AIConfiguration().memoryEnabled)
        var fresh = AIConfiguration()
        let freshChanged = fresh.applyMemoryDefault(hasSavedMemories: false)
        #expect(!freshChanged)
        var legacy = try JSONDecoder().decode(AIConfiguration.self, from: Data(#"{"providers":[],"memoryEnabled":false}"#.utf8))
        let legacyChanged = legacy.applyMemoryDefault(hasSavedMemories: false)
        #expect(legacyChanged)
        #expect(legacy.memoryEnabled)
        var chosen = legacy
        chosen.memoryEnabled = false
        var reloaded = try JSONDecoder().decode(AIConfiguration.self, from: JSONEncoder().encode(chosen))
        let reloadedChanged = reloaded.applyMemoryDefault(hasSavedMemories: false)
        #expect(!reloadedChanged)
        #expect(!reloaded.memoryEnabled)
    }

    @Test func memoryStaysOffForUsersWhoUsedItAndTurnedItOff() throws {
        var legacy = try JSONDecoder().decode(AIConfiguration.self, from: Data(#"{"providers":[],"memoryEnabled":false}"#.utf8))
        let legacyChanged = legacy.applyMemoryDefault(hasSavedMemories: true)
        #expect(legacyChanged)
        #expect(!legacy.memoryEnabled)
        #expect(legacy.memoryDefaultApplied)
    }
}
