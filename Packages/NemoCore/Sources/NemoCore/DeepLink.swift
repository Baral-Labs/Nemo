import Foundation

/// Parsed `nemo://` URL.
///
/// Supported forms:
/// - `nemo://open` — show the launcher
/// - `nemo://search?q=term` — show the launcher with a query
/// - `nemo://search?scope=files&q=term` — open a search scope
/// - `nemo://settings` — open Settings
/// - `nemo://settings/clipboard` — open a Settings pane
/// - `nemo://chat` — open AI Chat (`/<id>` selects a saved chat)
/// - `nemo://chat?prompt=text` — open a new chat with `text` in the composer (never sent automatically)
/// - `nemo://ai-command/<id>` — run an AI command
///
/// Links with the legacy URL scheme are accepted too.
public enum DeepLink: Equatable, Sendable {
    case open
    case search(query: String, scope: String? = nil)
    case settings(pane: String? = nil)
    case chat(id: String? = nil, prompt: String? = nil)
    case aiCommand(id: String)

    public init?(url: URL) {
        guard let scheme = url.scheme?.lowercased(), AppIdentity.urlSchemes.contains(scheme),
              let host = url.host()?.lowercased() else { return nil }

        switch host {
        case "open":
            self = .open
        case "search":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = items.first { $0.name == "q" }?.value ?? ""
            let scope = items.first { $0.name == "scope" }?.value?.lowercased()
            self = .search(query: query, scope: scope?.isEmpty == false ? scope : nil)
        case "settings":
            let pane = url.pathComponents.first { $0 != "/" }?.lowercased()
            self = .settings(pane: pane)
        case "chat":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let prompt = items.first { $0.name == "prompt" }?.value
            self = .chat(id: url.pathComponents.first { $0 != "/" }, prompt: prompt?.isEmpty == false ? prompt : nil)
        case "ai-command":
            guard let id = url.pathComponents.first(where: { $0 != "/" }) else { return nil }
            self = .aiCommand(id: id)
        default:
            return nil
        }
    }
}

extension DeepLink {
    /// The query and scope a `search` link may open the launcher with. Any app or web page can open a link,
    /// so one that would land in the shell (`scope=shell`, `>cmd` or the shell keyword) opens it empty,
    /// rather than with a command staged for an accidental ⏎.
    /// `scopeKeywords` maps each registered scope id to its keyword.
    public static func safeSearch(query: String, scope: String?,
                                  scopeKeywords: [String: String]) -> (query: String, scope: String?) {
        let shell = SearchScope.shell.id
        let landsIn: String?
        if let scope, scopeKeywords[scope] != nil {
            landsIn = scope
        } else if ShellPrefix.command(in: query) != nil {
            landsIn = shell
        } else {
            landsIn = ScopeKeyword.match(query, keywords: scopeKeywords)?.scopeID
        }
        return landsIn == shell ? ("", shell) : (query, scope)
    }
}

extension DeepLink {
    /// The `nemo://` URL that opens this link. Round-trips through `init(url:)`.
    public var url: URL {
        var components = URLComponents()
        components.scheme = AppIdentity.urlScheme
        var items: [URLQueryItem] = []
        switch self {
        case .open:
            components.host = "open"
        case .search(let query, let scope):
            components.host = "search"
            if let scope, !scope.isEmpty { items.append(URLQueryItem(name: "scope", value: scope)) }
            if !query.isEmpty { items.append(URLQueryItem(name: "q", value: query)) }
        case .settings(let pane):
            components.host = "settings"
            if let pane, !pane.isEmpty { components.path = "/" + pane }
        case .chat(let id, let prompt):
            components.host = "chat"
            if let id, !id.isEmpty { components.path = "/" + id }
            if let prompt, !prompt.isEmpty { items.append(URLQueryItem(name: "prompt", value: prompt)) }
        case .aiCommand(let id):
            components.host = "ai-command"
            components.path = "/" + id
        }
        components.queryItems = items.isEmpty ? nil : items
        return components.url ?? URL(string: "\(AppIdentity.urlScheme)://open")!
    }
}
