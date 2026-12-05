import Foundation

/// A focused search mode (Files, Contacts, Web, …) with its own provider, hotkey and keyword.
public struct SearchScope: Sendable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let symbolName: String
    public let placeholder: String
    /// Typing this keyword at the root and pressing Tab enters the scope (Space never does).
    public let defaultKeyword: String?
    /// Offered as a fallback ("Search Files for “…”") when a root query is typed.
    public let offersFallback: Bool
    /// Verb phrase for the fallback row (`"Ask AI"` → "Ask AI “…”"); `nil` uses "Search <title> for".
    public let fallbackVerb: String?

    public init(id: String, title: String, symbolName: String, placeholder: String, defaultKeyword: String? = nil,
                offersFallback: Bool = true, fallbackVerb: String? = nil) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
        self.placeholder = placeholder
        self.defaultKeyword = defaultKeyword
        self.offersFallback = offersFallback
        self.fallbackVerb = fallbackVerb
    }

    public static let files = SearchScope(id: "files", title: "Files", symbolName: "doc.text.magnifyingglass", placeholder: "Search files…", defaultKeyword: "ff")
    public static let contacts = SearchScope(id: "contacts", title: "Contacts", symbolName: "person.crop.circle", placeholder: "Search contacts…", defaultKeyword: "cc")
    public static let calendar = SearchScope(id: "calendar", title: "Calendar", symbolName: "calendar", placeholder: "Search events…", defaultKeyword: "cal")
    public static let reminders = SearchScope(id: "reminders", title: "Reminders", symbolName: "checklist", placeholder: "Search or add a reminder…", defaultKeyword: "rr")
    public static let browser = SearchScope(id: "browser", title: "Browser", symbolName: "bookmark", placeholder: "Search tabs, bookmarks and history…", defaultKeyword: "bb")
    public static let clipboard = SearchScope(id: "clipboard", title: "Clipboard History", symbolName: "doc.on.clipboard", placeholder: "Search clipboard history…", defaultKeyword: "vv", offersFallback: false)
    public static let menus = SearchScope(id: "menus", title: "Menu Items", symbolName: "menubar.rectangle", placeholder: "Search the front app's menus…", defaultKeyword: "mm", offersFallback: false)
    public static let transform = SearchScope(id: "transform", title: "Transform Clipboard", symbolName: "wand.and.stars", placeholder: "JSON, base64, URL, case… (applies to the clipboard)", defaultKeyword: "tt", offersFallback: false)
    public static let emoji = SearchScope(id: "emoji", title: "Emoji", symbolName: "face.smiling", placeholder: "Search emoji…", defaultKeyword: "ee", offersFallback: false)
    public static let processes = SearchScope(id: "processes", title: "Processes & Ports", symbolName: "cpu", placeholder: "Search processes, or :3000 for a port…", defaultKeyword: "ps", offersFallback: false)
    public static let notes = SearchScope(id: "notes", title: "Nemo Notes", symbolName: "note.text", placeholder: "Search notes, or type to create one…", defaultKeyword: "nn", offersFallback: false)
    public static let screenshots = SearchScope(id: "screenshots", title: "Screenshots", symbolName: "text.viewfinder", placeholder: "Search screenshots by the text in them…", defaultKeyword: "ss", offersFallback: false)
    public static let dictionary = SearchScope(id: "dictionary", title: "Dictionary", symbolName: "character.book.closed", placeholder: "Look up a word…", defaultKeyword: "def", offersFallback: false)
    public static let shell = SearchScope(id: "shell", title: "Shell", symbolName: "apple.terminal", placeholder: "Run a shell command…", defaultKeyword: "sh", offersFallback: false)
    public static let ai = SearchScope(id: "ai", title: "Ask AI", symbolName: "sparkles", placeholder: "Ask anything…", defaultKeyword: "ai", fallbackVerb: "Ask AI")
    public static let web = SearchScope(id: "web", title: "Web", symbolName: "globe", placeholder: "Search the web…", defaultKeyword: "w", offersFallback: false)
    public static let timer = SearchScope(id: "timer", title: "Timers", symbolName: "timer", placeholder: "timer 25m tea, 1h30m, 5 min pasta, or stopwatch…", defaultKeyword: "timer", offersFallback: false)
    public static let focus = SearchScope(id: "focus", title: "Focus", symbolName: "moon.fill", placeholder: "focus 25m, focus 1h, or focus end…", defaultKeyword: "focus", offersFallback: false)

    /// Scopes the Search Nemo App Intent offers. Shell is left out (nothing outside Nemo may stage a command)
    /// and so is Menu Items, which searches the front app's menus and so means nothing when run from Shortcuts.
    public static let intentScopes: [SearchScope] = [
        .files, .contacts, .calendar, .reminders, .browser, .clipboard, .transform, .emoji, .processes, .ai, .web,
    ]

    /// Root command that enters this scope.
    public var searchItem: SearchItem {
        SearchItem(
            stableKey: "scope.\(id)",
            title: fallbackVerb == nil ? "Search \(title)" : title,
            subtype: .systemCommand,
            keywords: [title, defaultKeyword].compactMap { $0 },
            target: .scope(id: id),
            symbolName: symbolName
        )
    }

    /// Fallback row that enters this scope with `query`.
    public func fallbackItem(for query: String) -> SearchItem {
        SearchItem(
            stableKey: "fallback.scope.\(id)",
            title: fallbackVerb.map { "\($0) “\(query)”" } ?? "Search \(title) for “\(query)”",
            subtype: .directSearch,
            target: .scope(id: id, query: query),
            symbolName: symbolName
        )
    }
}

public enum ScopeKeyword {
    /// The scope whose keyword prefixes `query` (`"f budget"` → files, `"budget"`), if any.
    /// `keywords` maps scope id to keyword; matching is case-insensitive and needs a space after the keyword.
    /// Used for Tab on `keyword rest` and for links, never while typing.
    public static func match(_ query: String, keywords: [String: String]) -> (scopeID: String, remainder: String)? {
        guard let space = query.firstIndex(of: " ") else { return nil }
        let head = query[..<space].lowercased()
        guard !head.isEmpty else { return nil }
        for (id, keyword) in keywords.sorted(by: { $0.key < $1.key }) {
            let keyword = keyword.trimmingCharacters(in: .whitespaces).lowercased()
            if !keyword.isEmpty, keyword == head {
                return (id, String(query[query.index(after: space)...]))
            }
        }
        return nil
    }

    /// The scope whose keyword is exactly `query` (ignoring case and surrounding spaces), for Tab-to-enter.
    public static func exact(_ query: String, keywords: [String: String]) -> String? {
        let head = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !head.isEmpty else { return nil }
        return keywords.sorted(by: { $0.key < $1.key })
            .first { $0.value.trimmingCharacters(in: .whitespaces).lowercased() == head }?.key
    }
}
