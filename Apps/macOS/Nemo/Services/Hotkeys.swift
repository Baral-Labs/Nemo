import KeyboardShortcuts
import NemoCore

extension KeyboardShortcuts.Name {
    static let toggleLauncher = Self("toggleLauncher", initial: .init(.space, modifiers: [.option]))
    /// AI at the cursor. Unset by default.
    static let aiAtCursor = Self("aiAtCursor")
    /// Opens (or closes) the AI Chat window. Unset by default.
    static let openChat = Self("openChat")

    /// Opens the launcher directly in `scope`. Unset by default.
    static func scope(_ scope: SearchScope) -> Self {
        Self("scope.\(scope.id)")
    }

    /// Launches the item with `stableKey` from anywhere. Slots are added in Settings › Favorites & Hotkeys.
    static func item(_ stableKey: String) -> Self {
        Self("item.\(stableKey)")
    }
}
