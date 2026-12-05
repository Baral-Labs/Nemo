import AppKit
import SwiftUI
import NemoCore

/// Dictionary scope (`def`, or `define <word>` in the root search): the offline macOS dictionary definition in the detail pane.
/// ↵ copies the definition.
@MainActor
final class DictionaryScopeProvider: ScopeProvider {
    let scope = SearchScope.dictionary

    private let dictionary: any DefinitionProvider
    private var current: (key: String, word: String, definition: String)?
    private static let disabledKey = "dictionary.disabled"
    private static let hintKey = "dictionary.hint"
    private static let missingKey = "dictionary.missing"
    private static let wordKey = "dictionary.word"

    init(dictionary: any DefinitionProvider = SystemDictionary()) {
        self.dictionary = dictionary
    }

    func search(_ query: String) async -> [ResultSection] {
        current = nil
        guard Preferences.scopeEnabled(.dictionary) else {
            return [ResultSection("Dictionary", items: [SearchItem(
                stableKey: Self.disabledKey,
                title: "Dictionary is off",
                subtitle: "Turn it on in Settings › Dictionary",
                subtype: .systemCommand,
                target: .command(id: Self.disabledKey),
                symbolName: "pause.circle"
            )])]
        }
        let dictionary = dictionary
        let result = await Task.detached(priority: .userInitiated) {
            DictionaryLookup.lookup(query, using: dictionary)
        }.value
        if Task.isCancelled { return [] }
        switch result {
        case .empty:
            return [ResultSection("Dictionary", items: [SearchItem(
                stableKey: Self.hintKey,
                title: "Type a word to define",
                subtitle: "Looks up the macOS dictionary offline",
                subtype: .systemCommand,
                target: .command(id: Self.hintKey),
                symbolName: "character.book.closed"
            )])]
        case .found(let word, let definition):
            current = (Self.wordKey, word, definition)
            return [ResultSection("Definition", items: [SearchItem(
                stableKey: Self.wordKey,
                title: word,
                subtitle: DictionaryQuery.summary(of: definition),
                subtype: .systemCommand,
                target: .command(id: Self.wordKey),
                symbolName: "character.book.closed"
            )])]
        case .notFound(let typed):
            current = (Self.missingKey, DictionaryLookup.trimPunctuation(typed).isEmpty ? typed : DictionaryLookup.trimPunctuation(typed), "")
            return [ResultSection("Dictionary", items: [SearchItem(
                stableKey: Self.missingKey,
                title: "No definition found",
                subtitle: "“\(typed)” isn't in the dictionaries · ↵ to look it up in Dictionary.app",
                subtype: .systemCommand,
                target: .command(id: Self.missingKey),
                symbolName: "questionmark.circle"
            )])]
        }
    }

    func primaryActionTitle(for item: SearchItem) -> String? {
        switch item.stableKey {
        case Self.disabledKey: "Open Settings"
        case Self.wordKey: "Copy Definition"
        case Self.missingKey: "Open in Dictionary"
        default: nil
        }
    }

    func activate(_ item: SearchItem, context: ScopeActionContext) -> Bool {
        switch item.stableKey {
        case Self.disabledKey:
            context.close()
            (NSApp.delegate as? AppDelegate)?.showSettings(pane: SettingsPane.dictionary.rawValue)
            return true
        case Self.wordKey:
            guard let current, current.key == Self.wordKey else { return true }
            context.copyWithHUD(current.definition)
            return true
        case Self.missingKey:
            guard let current else { return true }
            context.close()
            Self.openInDictionary(current.word)
            return true
        default:
            return true
        }
    }

    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction] {
        guard item.stableKey == Self.wordKey, let current else { return [] }
        return [
            LauncherAction(id: "copyDefinition", title: "Copy Definition", symbol: "doc.on.doc", shortcut: "⌘↵") {
                context.copyWithHUD(current.definition)
            },
            LauncherAction(id: "copyWord", title: "Copy Word", symbol: "textformat", shortcut: "⇧⌘C") {
                context.copyWithHUD(current.word)
            },
            LauncherAction(id: "openInDictionary", title: "Open in Dictionary", symbol: "book", shortcut: "⌘O") {
                context.close()
                Self.openInDictionary(current.word)
            },
        ]
    }

    func detail(for item: SearchItem, context: ScopeActionContext) -> AnyView? {
        guard item.stableKey == Self.wordKey, let current else { return nil }
        return AnyView(DefinitionDetailView(word: current.word, definition: current.definition))
    }

    private static func openInDictionary(_ word: String) {
        guard let url = URL(string: "dict://" + (word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? word)) else { return }
        NSWorkspace.shared.open(url)
    }
}

private struct DefinitionDetailView: View {
    let word: String
    let definition: String

    var body: some View {
        ScrollView {
            Text(definition)
                .font(.system(size: 13))
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(16)
        }
        .scrollIndicators(.automatic)
        .accessibilityLabel("Definition of \(word)")
    }
}
