import Observation
import SwiftUI

/// A page in the Settings window. The raw value is used by `nemo://settings/<pane>`.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general, appearance
    case favorites, scopes, files, shell, web, routing, clipboard, notes, screenshots, dictionary, scripts, aliases
    case ai, tasks, connectors, focus
    case permissions, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .favorites: "Favorites & Hotkeys"
        case .scopes: "Scopes & Hotkeys"
        case .files: "Files & Terminal"
        case .shell: "Shell Commands"
        case .web: "Browser & Web"
        case .routing: "Link Routing"
        case .clipboard: "Clipboard"
        case .notes: "Notes"
        case .screenshots: "Screenshots"
        case .dictionary: "Dictionary"
        case .scripts: "Scripts & Shortcuts"
        case .aliases: "Aliases"
        case .ai: "AI"
        case .tasks: "Scheduled Tasks"
        case .connectors: "Connectors"
        case .focus: "Focus & Menu Bar"
        case .permissions: "Permissions"
        case .about: "About"
        }
    }

    var subtitle: String {
        switch self {
        case .general: "Launcher hotkey, window position, startup and quick toggles."
        case .appearance: "Light, dark, or follow the system."
        case .favorites: "Pinned items for the empty launcher, and global hotkeys for any item."
        case .scopes: "Keywords and hotkeys that open a search scope directly."
        case .files: "File search, excluded folders, terminal and editor."
        case .shell: "Run commands from the launcher without opening a terminal."
        case .web: "Bookmarks, history, search engine, suggestions and web results."
        case .routing: "Send websites from other apps to the right browser and profile."
        case .clipboard: "Clipboard history, hotkey, quick paste, retention and ignored apps."
        case .notes: "Quick Markdown notes in a floating window, searchable from the launcher."
        case .screenshots: "Find screenshots by the text in them. Off until you turn it on."
        case .dictionary: "Look up word definitions offline with the macOS dictionary."
        case .scripts: "Script command folders and Shortcuts."
        case .aliases: "Short names that rank any item first."
        case .ai: "Providers, keys and default models for Quick AI, chat and AI commands."
        case .tasks: "Prompts the AI agent runs for you on a schedule, such as every weekday at 8am."
        case .connectors: "MCP servers that give the AI agent extra tools, such as a database or an issue tracker."
        case .focus: "Blocked apps and websites for Focus sessions, and the next meeting in the menu bar."
        case .permissions: "What Nemo can access on this Mac, and why."
        case .about: "Version and acknowledgements."
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape.fill"
        case .appearance: "circle.lefthalf.filled"
        case .favorites: "star.fill"
        case .scopes: "command"
        case .files: "folder.fill"
        case .shell: "apple.terminal.fill"
        case .web: "globe"
        case .routing: "arrow.triangle.branch"
        case .clipboard: "doc.on.clipboard.fill"
        case .notes: "note.text"
        case .screenshots: "text.viewfinder"
        case .dictionary: "character.book.closed"
        case .scripts: "terminal.fill"
        case .aliases: "character.cursor.ibeam"
        case .ai: "sparkles"
        case .tasks: "clock.badge.checkmark.fill"
        case .connectors: "powerplug.fill"
        case .focus: "moon.fill"
        case .permissions: "hand.raised.fill"
        case .about: "info.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .general: .gray
        case .appearance: .indigo
        case .favorites: .yellow
        case .scopes: .purple
        case .files: .blue
        case .shell: .black
        case .web: .teal
        case .routing: .blue
        case .clipboard: .orange
        case .notes: .yellow
        case .screenshots: .teal
        case .dictionary: .brown
        case .scripts: Color(white: 0.25)
        case .aliases: .pink
        case .ai: Color(red: 0.62, green: 0.32, blue: 0.96)
        case .tasks: .green
        case .connectors: .mint
        case .focus: .indigo
        case .permissions: .blue
        case .about: .gray
        }
    }

    /// Extra words matched by the sidebar search field.
    var keywords: [String] {
        switch self {
        case .general: ["hotkey", "shortcut", "login", "startup", "menu bar", "icon", "clear", "reset", "position", "move", "window", "focus", "do not disturb", "wifi", "bluetooth", "hidden files", "toggle"]
        case .appearance: ["theme", "dark", "light", "system", "glass"]
        case .favorites: ["favorite", "pin", "star", "hotkey", "shortcut", "global", "quicklink"]
        case .scopes: ["keyword", "hotkey", "contacts", "calendar", "reminders", "emoji", "files", "web"]
        case .shell: ["shell", "command", "terminal", "zsh", "bash", "history", "timeout", ">"]
        case .files: ["finder", "terminal", "editor", "excluded", "content", "spotlight", "iterm", "ghostty", "warp"]
        case .web: ["bookmarks", "history", "tabs", "safari", "chrome", "search engine", "google", "suggestions", "bang", "brave", "kagi", "searxng", "api key"]
        case .routing: ["browser", "safari", "chrome", "brave", "helium", "dia", "arc", "profile", "route", "link", "website", "domain", "default browser", "air traffic"]
        case .clipboard: ["history", "paste", "hotkey", "quick paste", "⌘1", "retention", "ignored", "password"]
        case .notes: ["note", "notes", "markdown", "nn", "memo", "write", "floating", "scratch"]
        case .screenshots: ["screenshot", "ocr", "text", "image", "ss", "vision", "index", "screen capture", "folder", "privacy"]
        case .dictionary: ["dictionary", "define", "definition", "def", "word", "meaning", "lookup", "thesaurus"]
        case .scripts: ["script", "shortcuts", "raycast", "folder"]
        case .aliases: ["alias", "rename", "nickname"]
        case .ai: ["ai", "model", "openai", "anthropic", "claude", "codex", "chatgpt", "subscription", "gemini", "copilot", "github", "ollama", "lm studio", "openrouter", "groq", "hermes", "nous", "apple intelligence", "api key", "chat", "llm"]
        case .connectors: ["mcp", "connector", "server", "model context protocol", "integration", "plugin", "tools", "stdio", "remote"]
        case .tasks: ["schedule", "cron", "automation", "recurring", "daily", "weekly", "agent", "task", "background", "repeat"]
        case .focus: ["focus", "timer", "block", "distraction", "pomodoro", "website", "apps", "meeting", "calendar", "menu bar", "countdown", "join", "zoom"]
        case .permissions: ["privacy", "accessibility", "full disk access", "screen recording", "contacts", "calendars", "reminders", "automation"]
        case .about: ["version", "license", "acknowledgements"]
        }
    }

    static let groups: [[SettingsPane]] = [
        [.general, .appearance],
        [.favorites, .scopes, .aliases],
        [.files, .shell, .web, .routing, .clipboard, .notes, .screenshots, .dictionary, .scripts],
        [.ai, .tasks, .connectors, .focus],
        [.permissions, .about],
    ]

    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return title.localizedCaseInsensitiveContains(query)
            || keywords.contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

/// Selected pane, shared with `SettingsWindowController` so deep links can switch pages.
@MainActor @Observable
final class SettingsRouter {
    var pane: SettingsPane? = .general
}

struct SettingsView: View {
    let model: LauncherModel
    @Bindable var router: SettingsRouter
    @State private var search = ""

    var body: some View {
        // A fixed-width sidebar rather than NavigationSplitView: the system split view lets a drag collapse the
        // sidebar, and with the toggle removed there would be no way to bring it back.
        HStack(spacing: 0) {
            sidebar
                .frame(width: 240)
            Divider()
            NavigationStack {
                detail(for: router.pane ?? .general)
                    .navigationTitle((router.pane ?? .general).title)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 720, minHeight: 480)
        .onChange(of: search) {
            if let first = SettingsPane.allCases.first(where: { $0.matches(search) }),
               !(router.pane?.matches(search) ?? false) {
                router.pane = first
            }
        }
    }

    private var sidebar: some View {
        List(selection: $router.pane) {
            ForEach(Array(SettingsPane.groups.enumerated()), id: \.offset) { _, group in
                let panes = group.filter { $0.matches(search) }
                if !panes.isEmpty {
                    Section {
                        ForEach(panes) { pane in
                            Label { Text(pane.title) } icon: { SettingsIcon(pane: pane, size: 20) }
                                .tag(pane)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            TextField("Search", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private func detail(for pane: SettingsPane) -> some View {
        switch pane {
        case .general: GeneralSettingsView()
        case .appearance: AppearanceSettingsView()
        case .favorites: FavoritesSettingsView(model: model)
        case .scopes: ScopeSettingsView(model: model)
        case .files: FilesSettingsView()
        case .shell: ShellSettingsView()
        case .web: WebSettingsView()
        case .routing: LinkRoutingSettingsView()
        case .clipboard: ClipboardSettingsView()
        case .notes: NotesSettingsView()
        case .screenshots: ScreenshotsSettingsView()
        case .dictionary: DictionarySettingsView()
        case .scripts: ScriptSettingsView()
        case .aliases: AliasSettingsView(model: model)
        case .ai: AISettingsView()
        case .tasks: ScheduledTasksSettingsView()
        case .connectors: ConnectorsSettingsView()
        case .focus: FocusSettingsView()
        case .permissions: PermissionsSettingsView()
        case .about: AboutSettingsView()
        }
    }
}

/// System Settings–style colored tile with a white symbol.
struct SettingsIcon: View {
    let symbolName: String
    let tint: Color
    var size: CGFloat = 20

    init(pane: SettingsPane, size: CGFloat = 20) {
        self.init(symbolName: pane.symbolName, tint: pane.tint, size: size)
    }

    init(symbolName: String, tint: Color, size: CGFloat = 20) {
        self.symbolName = symbolName
        self.tint = tint
        self.size = size
    }

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(tint.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbolName)
                    .font(.system(size: size * 0.55, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .shadow(color: .black.opacity(0.12), radius: 0.5, y: 0.5)
    }
}

/// Large icon, title and one-line description at the top of a pane.
struct SettingsHeader: View {
    let pane: SettingsPane

    var body: some View {
        Section {
            HStack(spacing: 14) {
                SettingsIcon(pane: pane, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(pane.title).font(.title3.weight(.semibold))
                    Text(pane.subtitle).font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// Grouped form with the pane header on top.
struct SettingsForm<Content: View>: View {
    let pane: SettingsPane
    @ViewBuilder let content: Content

    var body: some View {
        Form {
            SettingsHeader(pane: pane)
            content
        }
        .formStyle(.grouped)
    }
}

/// Section footer text in the System Settings style.
struct SettingsFooter: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}
