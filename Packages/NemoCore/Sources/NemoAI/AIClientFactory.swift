import Foundation
import NemoCore

/// API keys live only in the Keychain, one item per provider (`ai.<providerID>`).
public struct AIKeyStore: Sendable {
    private let keychain: Keychain

    public init(keychain: Keychain = Keychain()) {
        self.keychain = keychain
    }

    static func account(for providerID: String) -> String { "ai.\(providerID)" }

    public func key(for providerID: String) -> String? {
        keychain.string(for: Self.account(for: providerID))
    }

    @discardableResult
    public func setKey(_ key: String?, for providerID: String) -> Bool {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        return keychain.set(trimmed?.isEmpty == false ? trimmed : nil, for: Self.account(for: providerID))
    }

    public func hasKey(for providerID: String) -> Bool { key(for: providerID)?.isEmpty == false }
}

public enum AIClientFactory {
    public static func make(config: AIProviderConfig, apiKey: String?,
                            transport: any HTTPTransport = URLSessionTransport()) throws -> any AIClient {
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let usableKey = key?.isEmpty == false ? key : nil
        if config.kind.requiresAPIKey, usableKey == nil { throw AIError.missingAPIKey(config.name) }

        func baseURL() throws -> URL {
            try config.validatedBaseURL()
        }

        switch config.kind.wireProtocol {
        case .openAICompatible:
            return OpenAICompatibleClient(
                baseURL: try baseURL(),
                apiKey: usableKey,
                kind: config.kind,
                transport: transport
            )
        case .anthropic:
            return AnthropicClient(baseURL: try baseURL(), apiKey: usableKey ?? "", transport: transport)
        case .gemini:
            return GeminiClient(baseURL: try baseURL(), apiKey: usableKey ?? "", transport: transport)
        case .appleOnDevice:
            return AppleOnDeviceClient()
        case .copilotACP:
            #if os(macOS)
            guard let executable = CopilotCLI.locate(override: config.executablePath) else {
                throw AIError.unavailable("Install the GitHub Copilot CLI (brew install copilot-cli), then sign in from Settings › AI.")
            }
            return CopilotACPClient(executable: executable)
            #else
            throw AIError.unavailable("GitHub Copilot is only available on macOS.")
            #endif
        case .claudeCLI:
            #if os(macOS)
            guard let executable = ClaudeCLI.locate(override: config.executablePath) else {
                throw AIError.unavailable("Install Claude Code (curl -fsSL https://claude.ai/install.sh | bash), then sign in from Settings › AI.")
            }
            return ClaudeCLIClient(executable: executable)
            #else
            throw AIError.unavailable("Claude (Subscription) is only available on macOS.")
            #endif
        case .codexCLI:
            #if os(macOS)
            guard let executable = CodexCLI.locate(override: config.executablePath) else {
                throw AIError.unavailable("Install the OpenAI Codex CLI (npm i -g @openai/codex), then sign in from Settings › AI.")
            }
            return CodexCLIClient(executable: executable)
            #else
            throw AIError.unavailable("OpenAI (Subscription) is only available on macOS.")
            #endif
        }
    }

    public static func make(config: AIProviderConfig, keyStore: AIKeyStore = AIKeyStore()) throws -> any AIClient {
        return try make(
            config: config,
            apiKey: config.kind.usesAPIKey ? keyStore.key(for: config.id) : nil
        )
    }
}
