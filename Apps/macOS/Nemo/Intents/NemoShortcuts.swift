import AppIntents
import CoreSpotlight
import OSLog
import NemoAI
import NemoCore

/// Nemo's actions for Siri, Spotlight and the Shortcuts gallery. Phrases can't hold free-text
/// parameters, so each intent asks for them after it starts.
struct NemoShortcuts: AppShortcutsProvider {
    static let shortcutTileColor: ShortcutTileColor = .blue

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskNemoIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Ask \(.applicationName) a question",
                "Ask \(.applicationName) something",
            ],
            shortTitle: "Ask Nemo",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: RunAICommandIntent(),
            phrases: [
                "Run a \(.applicationName) AI command",
                "Run an AI command in \(.applicationName)",
            ],
            shortTitle: "Run AI Command",
            systemImageName: "wand.and.stars"
        )
        AppShortcut(
            intent: SearchNemoIntent(),
            phrases: [
                "Search \(.applicationName)",
                "Search with \(.applicationName)",
                "Open the \(.applicationName) launcher",
            ],
            shortTitle: "Search Nemo",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: OpenNemoChatIntent(),
            phrases: [
                "Open \(.applicationName) Chat",
                "Chat with \(.applicationName)",
            ],
            shortTitle: "Open Nemo Chat",
            systemImageName: "bubble.left.and.text.bubble.right"
        )
    }
}

/// Keeps what the system knows about Nemo's AI commands in step with Settings.
@MainActor
enum IntentDonations {
    private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "AppIntents")
    private static var donated: [String]?

    /// Call whenever the enabled AI commands may have changed; does nothing when they haven't.
    static func commandsChanged() {
        let commands = AISettings.shared.configuration.allCommands
        let signature = commands.map { "\($0.id)|\($0.name)|\($0.keyword)" }
        guard signature != donated else { return }
        donated = signature
        if #available(macOS 15.0, *) {
            Task { await index(commands) }
        }
    }

    @available(macOS 15.0, *)
    private static func index(_ commands: [AICommand]) async {
        let index = CSSearchableIndex.default()
        do {
            try await index.deleteAppEntities(ofType: AICommandEntity.self)
            try await index.indexAppEntities(commands.map(AICommandEntity.init))
        } catch {
            logger.error("Couldn't index AI commands: \(error.localizedDescription, privacy: .public)")
        }
    }
}

@available(macOS 15.0, *)
extension AICommandEntity: IndexedEntity {}
