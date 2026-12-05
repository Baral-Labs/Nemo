import AppKit
import OSLog
import SwiftUI
import NemoCore

/// `ee`: emoji grid grouped by Unicode category, with Frequently Used first. ↵ pastes into the front app, ⌘↵ copies.
@MainActor
final class EmojiScopeProvider: ScopeProvider {
    static let keyPrefix = "emoji:"
    let scope = SearchScope.emoji
    let gridColumns: Int? = 8

    private lazy var catalog = EmojiCatalog(names: Self.systemNames())
    private var names: [String: String] = [:]
    private static let recentsKey = "emoji.recents"
    private static let maxRecents = 16

    func search(_ query: String) async -> [ResultSection] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        var sections: [ResultSection] = []
        if trimmed.isEmpty {
            let recents = UserDefaults.standard.stringArray(forKey: Self.recentsKey) ?? []
            let byCharacter = Dictionary(catalog.emoji.map { ($0.character, $0) }, uniquingKeysWith: { first, _ in first })
            let recentItems = recents.map { byCharacter[$0] ?? Emoji(character: $0, name: $0) }
            if !recentItems.isEmpty { sections.append(ResultSection("Frequently Used", items: recentItems.map(item))) }
            sections += catalog.groups.map { ResultSection($0.name, items: $0.emoji.map(item)) }
        } else {
            let results = catalog.search(trimmed, limit: 400)
            if !results.isEmpty { sections.append(ResultSection("Results", items: results.map(item))) }
        }
        return sections
    }

    func primaryActionTitle(for item: SearchItem) -> String? {
        ScopeActionContext.pasteTitle
    }

    func activate(_ item: SearchItem, context: ScopeActionContext) -> Bool {
        guard let character = character(of: item) else { return false }
        remember(character)
        context.paste(character)
        return true
    }

    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction] {
        guard let character = character(of: item) else { return [] }
        var actions: [LauncherAction] = []
        if PasteSimulator.canPostEvents {
            actions.append(LauncherAction(id: "copyEmoji", title: "Copy Emoji", symbol: "doc.on.doc", shortcut: "⌘↵") { [weak self] in
                self?.remember(character)
                context.copyWithHUD(character)
            })
        }
        let name = names[character] ?? item.title
        actions.append(LauncherAction(id: "copyEmojiName", title: "Copy Name", symbol: "textformat", shortcut: "⇧⌘C") {
            context.copyWithHUD(name)
        })
        return actions
    }

    private func item(_ emoji: Emoji) -> SearchItem {
        names[emoji.character] = emoji.name
        return SearchItem(
            stableKey: Self.keyPrefix + emoji.character,
            title: emoji.name.prefix(1).uppercased() + emoji.name.dropFirst(),
            subtitle: emoji.character,
            subtype: .systemCommand,
            target: .command(id: Self.keyPrefix + emoji.character)
        )
    }

    private func character(of item: SearchItem) -> String? {
        guard item.stableKey.hasPrefix(Self.keyPrefix) else { return nil }
        return String(item.stableKey.dropFirst(Self.keyPrefix.count))
    }

    private func remember(_ character: String) {
        var recents = UserDefaults.standard.stringArray(forKey: Self.recentsKey) ?? []
        recents.removeAll { $0 == character }
        recents.insert(character, at: 0)
        UserDefaults.standard.set(Array(recents.prefix(Self.maxRecents)), forKey: Self.recentsKey)
    }

    /// Localized emoji names shipped with macOS (the same ones the Character Viewer searches).
    private static func systemNames() -> [String: String]? {
        let base = "/System/Library/PrivateFrameworks/CoreEmoji.framework/Resources"
        let languages = Locale.preferredLanguages.flatMap { language -> [String] in
            let identifier = language.replacingOccurrences(of: "-", with: "_")
            return [identifier, String(identifier.prefix(while: { $0 != "_" }))]
        } + ["en"]
        for language in languages {
            let path = "\(base)/\(language).lproj/AppleName.strings"
            if let names = NSDictionary(contentsOfFile: path) as? [String: String], !names.isEmpty {
                return names
            }
        }
        Logger(subsystem: AppIdentity.bundleIdentifier, category: "emoji").info("System emoji names unavailable; using Unicode names")
        return nil
    }
}
