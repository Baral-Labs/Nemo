import KeyboardShortcuts
import SwiftUI
import NemoCore

// MARK: - General

struct GeneralSettingsView: View {
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var launchAtLoginError: String?
    @AppStorage(Preferences.Key.popToRootSeconds) private var popToRootSeconds = Preferences.defaultPopToRootSeconds
    @AppStorage(Preferences.Key.showMenuBarIcon) private var showMenuBarIcon = true
    @AppStorage(Preferences.Key.rememberLauncherPosition) private var rememberPosition = true
    @AppStorage(Preferences.Key.focusShortcutName) private var focusShortcutName = Preferences.defaultFocusShortcutName
    @State private var hasSavedPosition = LauncherPositionStore.hasSavedPositions

    var body: some View {
        SettingsForm(pane: .general) {
            Section {
                LabeledContent("Launcher hotkey") {
                    KeyboardShortcuts.Recorder(for: .toggleLauncher)
                }
                Picker("Clear search after", selection: $popToRootSeconds) {
                    Text("Immediately").tag(0)
                    Text("30 seconds").tag(30)
                    Text("90 seconds").tag(90)
                    Text("3 minutes").tag(180)
                    Text("Never").tag(-1)
                }
            } header: {
                Text("Launcher")
            } footer: {
                SettingsFooter("After the launcher has been hidden this long, it opens with an empty search.")
            }
            Section {
                Toggle("Remember window position", isOn: $rememberPosition)
                LabeledContent("Saved positions") {
                    Button("Reset to Center") {
                        LauncherPositionStore.reset()
                        hasSavedPosition = false
                    }
                    .disabled(!hasSavedPosition)
                }
            } header: {
                Text("Window")
            } footer: {
                SettingsFooter("Drag the launcher by its search bar or footer. When remembered, it reopens where you left it, separately for each display.")
            }
            .onAppear { hasSavedPosition = LauncherPositionStore.hasSavedPositions }
            Section {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        if let error = LaunchAtLogin.setEnabled(enabled) {
                            launchAtLoginError = error.localizedDescription
                            launchAtLogin = LaunchAtLogin.isEnabled
                        } else {
                            launchAtLoginError = nil
                        }
                    }
                Toggle("Show menu bar icon", isOn: $showMenuBarIcon)
                LabeledContent("Quit shortcut", value: "Press ⌘Q twice within 2 seconds")
            } header: {
                Text("Startup")
            } footer: {
                if let launchAtLoginError {
                    Text(launchAtLoginError).font(.caption).foregroundStyle(.red)
                } else if LaunchAtLogin.requiresApproval {
                    SettingsFooter("Approve Nemo in System Settings › General › Login Items.")
                } else if !showMenuBarIcon {
                    SettingsFooter("The icon still appears while a timer or Focus session is running. To get back here, open Nemo again from Finder or Spotlight, press ⌘, in the launcher, or type Settings.")
                }
            }
            Section {
                LabeledContent("Shortcuts app") {
                    Button("Open Shortcuts") {
                        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.shortcuts") {
                            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                        }
                    }
                }
            } header: {
                Text("Shortcuts & Siri")
            } footer: {
                SettingsFooter("Nemo's actions (Ask Nemo, Run Nemo AI Command, Search Nemo and Open Nemo Chat) are available in Shortcuts and to Siri, for example “Ask Nemo”. Ask Nemo and AI commands use your default AI model and never run tools.")
            }
            Section {
                LabeledContent("Do Not Disturb shortcut") {
                    TextField("Shortcut name", text: $focusShortcutName)
                        .labelsHidden()
                        .frame(maxWidth: 220)
                }
            } header: {
                Text("Quick Toggles")
            } footer: {
                SettingsFooter("Search “Toggle Wi-Fi”, “Toggle Bluetooth”, “Toggle Hidden Files” or “Toggle Do Not Disturb”. macOS has no Focus API, so Do Not Disturb runs a Shortcut with this name: create it with Set Focus › Do Not Disturb › Toggle. Bluetooth works best with blueutil (brew install blueutil).")
            }
        }
    }
}

// MARK: - Appearance

struct AppearanceSettingsView: View {
    @AppStorage(Preferences.Key.appearance) private var appearance = Preferences.Appearance.system

    var body: some View {
        SettingsForm(pane: .appearance) {
            Section {
                HStack(spacing: 18) {
                    ForEach(Preferences.Appearance.allCases) { option in
                        AppearanceCard(option: option, isSelected: appearance == option) {
                            appearance = option
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            } header: {
                Text("Theme")
            } footer: {
                SettingsFooter("The launcher uses translucent Liquid Glass over your desktop. System follows the Mac's light or dark setting.")
            }
        }
    }
}

private struct AppearanceCard: View {
    let option: Preferences.Appearance
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                preview
                    .frame(width: 116, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.15),
                                          lineWidth: isSelected ? 3 : 1)
                    }
                Text(option.title)
                    .font(.callout.weight(isSelected ? .semibold : .regular))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var preview: some View {
        switch option {
        case .light: MiniLauncher(dark: false)
        case .dark: MiniLauncher(dark: true)
        case .system:
            ZStack {
                MiniLauncher(dark: false)
                MiniLauncher(dark: true)
                    .mask {
                        GeometryReader { geo in
                            Path { path in
                                path.move(to: CGPoint(x: geo.size.width, y: 0))
                                path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                                path.addLine(to: CGPoint(x: 0, y: geo.size.height))
                                path.closeSubpath()
                            }
                        }
                    }
            }
        }
    }
}

/// Tiny drawing of the launcher over a wallpaper-like gradient.
private struct MiniLauncher: View {
    let dark: Bool

    var body: some View {
        ZStack {
            LinearGradient(colors: dark ? [Color(red: 0.12, green: 0.1, blue: 0.3), Color(red: 0.05, green: 0.2, blue: 0.3)]
                                        : [Color(red: 0.55, green: 0.75, blue: 1), Color(red: 0.95, green: 0.7, blue: 0.85)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(alignment: .leading, spacing: 5) {
                Capsule().fill(fg.opacity(0.55)).frame(width: 46, height: 5)
                Rectangle().fill(fg.opacity(0.12)).frame(height: 1)
                ForEach(0..<3) { row in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(row == 0 ? Color.accentColor : fg.opacity(0.35))
                            .frame(width: 7, height: 7)
                        Capsule().fill(fg.opacity(0.35)).frame(width: CGFloat(40 - row * 8), height: 4)
                    }
                    .padding(2)
                    .background(row == 0 ? fg.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 3))
                }
            }
            .padding(7)
            .frame(width: 86, alignment: .leading)
            .background(dark ? Color.black.opacity(0.45) : Color.white.opacity(0.6),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(dark ? 0.15 : 0.7), lineWidth: 0.5))
        }
    }

    private var fg: Color { dark ? .white : .black }
}

// MARK: - Scopes

struct ScopeSettingsView: View {
    let model: LauncherModel

    var body: some View {
        SettingsForm(pane: .scopes) {
            Section {
                ForEach(model.scopes) { scope in
                    ScopeRow(scope: scope)
                }
            } header: {
                HStack {
                    Text("Scope")
                    Spacer()
                    Text("Keyword").frame(width: 70, alignment: .leading)
                    Text("Hotkey").frame(width: 130, alignment: .leading)
                }
            } footer: {
                SettingsFooter("Type a keyword and press Tab to search a scope (“cc john” then Tab searches for “john”), or give it its own hotkey.")
            }
        }
    }
}

// MARK: - Files

struct FilesSettingsView: View {
    @AppStorage(Preferences.Key.terminalBundleID) private var terminalID = "com.apple.Terminal"
    @AppStorage(Preferences.Key.editorBundleID) private var editorID = ""
    @AppStorage(Preferences.Key.fileContentSearch) private var fileContentSearch = true
    @AppStorage(Preferences.Key.excludedFolders) private var excludedFolders = FileSearch.defaultExcludedFolders.joined(separator: "\n")

    var body: some View {
        SettingsForm(pane: .files) {
            Section {
                Toggle("Search file contents", isOn: $fileContentSearch)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Excluded folders")
                        Spacer()
                        Button("Restore Defaults") {
                            excludedFolders = FileSearch.defaultExcludedFolders.joined(separator: "\n")
                        }
                        .controlSize(.small)
                    }
                    TextEditor(text: $excludedFolders)
                        .font(.system(.body, design: .monospaced))
                        .frame(height: 110)
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
                }
            } header: {
                Text("Search")
            } footer: {
                SettingsFooter("Content search lists documents whose text matches, below name matches. Excluded folders (one per line, ~ allowed) never appear; man pages, caches and dependencies are always hidden.")
            }
            Section {
                Picker("Open in terminal", selection: $terminalID) {
                    ForEach(TerminalLauncher.installed) { app in
                        Text(app.name).tag(app.bundleID)
                    }
                }
                Picker("Open in code editor", selection: $editorID) {
                    Text("Automatic").tag("")
                    ForEach(TerminalLauncher.installedEditors) { app in
                        Text(app.name).tag(app.bundleID)
                    }
                }
            } header: {
                Text("Finder Actions")
            } footer: {
                SettingsFooter("Used by “Open Terminal Here” and “Open in Editor” for the frontmost Finder folder or selected files.")
            }
        }
    }
}

// MARK: - Browser & Web

struct WebSettingsView: View {
    @AppStorage(Preferences.Key.webSearchEngine) private var engineID = WebSearchEngine.google.id
    @AppStorage(Preferences.Key.webSuggestions) private var showsSuggestions = true
    @AppStorage(Preferences.Key.bookmarksInRoot) private var bookmarksInRoot = true

    var body: some View {
        SettingsForm(pane: .web) {
            Section {
                Toggle("Show bookmarks in root search", isOn: $bookmarksInRoot)
                    .onChange(of: bookmarksInRoot) {
                        (NSApp.delegate as? AppDelegate)?.rootItemsChanged()
                    }
                if !BrowserDataStore.shared.blockedBrowsers.isEmpty {
                    LabeledContent("\(BrowserDataStore.shared.blockedBrowserNames) need Full Disk Access") {
                        Button("Open Privacy Settings") {
                            if let url = URL(string: BrowserDataStore.fullDiskAccessURL) { NSWorkspace.shared.open(url) }
                        }
                    }
                }
            } header: {
                Text("Browser")
            } footer: {
                SettingsFooter("Choose which browsers Nemo may access below. All are off by default. Bookmarks and history stay on this Mac; page text attached to Chat or read by AI may be sent to your selected AI provider.")
            }
            Section {
                ForEach(BrowserDefinition.all) { browser in
                    BrowserAccessToggle(browser: browser)
                }
            } header: {
                Text("Browser Access")
            } footer: {
                SettingsFooter("Enables bookmarks, history, open tabs, copying the current page link, AI page reading and Focus site blocking for that browser. macOS permissions are still required. Turning a browser off removes its cached results immediately. Firefox supports bookmarks and history only.")
            }
            Section {
                Picker("Default search engine", selection: $engineID) {
                    ForEach(WebSearchEngine.builtIn) { engine in
                        Text(engine.name).tag(engine.id)
                    }
                }
                Toggle("Show search suggestions", isOn: $showsSuggestions)
            } header: {
                Text("Web Search")
            } footer: {
                SettingsFooter("Suggestions send what you type in the Web scope to the search provider. Type !bang (like !yt or !gh) to search a site directly.")
            }
            WebResultsSettingsSection()
        }
    }
}

private struct BrowserAccessToggle: View {
    let browser: BrowserDefinition
    @AppStorage private var enabled: Bool

    init(browser: BrowserDefinition) {
        self.browser = browser
        _enabled = AppStorage(wrappedValue: false, Preferences.Key.browserEnabled(browser.id))
    }

    var body: some View {
        Toggle(browser.name, isOn: $enabled)
            .onChange(of: enabled) {
                BrowserDataStore.shared.accessChanged()
                BrowserTabsService.shared.accessChanged()
                (NSApp.delegate as? AppDelegate)?.rootItemsChanged()
            }
    }
}

// MARK: - Clipboard

struct ClipboardSettingsView: View {
    var body: some View {
        SettingsForm(pane: .clipboard) {
            ClipboardSettingsSection()
        }
    }
}

// MARK: - Scripts

struct ScriptSettingsView: View {
    var body: some View {
        SettingsForm(pane: .scripts) {
            ScriptCommandsSettingsSection()
        }
    }
}

private struct ScriptCommandsSettingsSection: View {
    @State private var folders = Preferences.scriptFolders
    @State private var selection: String?

    var body: some View {
        Section {
            LabeledContent("Default folder") {
                Button("Open") { NSWorkspace.shared.open(ScriptCommandStore.defaultFolder) }
                Button("New Script Command…") {
                    if let url = ScriptCommandStore.shared.createTemplate() {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Extra folders")
                    Spacer()
                    Button("Add Folder…", action: addFolder).controlSize(.small)
                    Button("Remove") {
                        folders.removeAll { $0 == selection }
                        save()
                    }
                    .controlSize(.small)
                    .disabled(selection == nil)
                }
                List(folders, id: \.self, selection: $selection) { folder in
                    Text((folder as NSString).abbreviatingWithTildeInPath).font(.system(.body, design: .monospaced))
                }
                .frame(height: 90)
            }
        } header: {
            Text("Script Commands")
        } footer: {
            SettingsFooter("Scripts with @raycast metadata appear in search. Also scanned: ~/raycast/script-commands, ~/.config/raycast/script-commands. Your Shortcuts.app shortcuts appear too.")
        }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !folders.contains(url.path(percentEncoded: false)) {
            folders.append(url.path(percentEncoded: false))
        }
        save()
    }

    private func save() {
        Preferences.scriptFolders = folders
        ScriptCommandStore.shared.refresh()
    }
}

private struct ClipboardSettingsSection: View {
    @AppStorage(Preferences.Key.clipboardHistory) private var isEnabled = true
    @AppStorage(Preferences.Key.clipboardRetentionDays) private var retentionDays = 90
    @AppStorage(Preferences.Key.clipboardMaxEntries) private var maxEntries = 1000
    @AppStorage(Preferences.Key.clipboardExcludedApps) private var excludedApps = ClipboardRules.defaultExcludedApps.joined(separator: "\n")

    var body: some View {
        Section {
            Toggle("Record clipboard history", isOn: $isEnabled)
                .onChange(of: isEnabled) { ClipboardService.shared.updateMonitoring() }
            LabeledContent("Open clipboard history") {
                KeyboardShortcuts.Recorder(for: .scope(.clipboard))
            }
            Picker("Keep items for", selection: $retentionDays) {
                Text("1 day").tag(1)
                Text("1 week").tag(7)
                Text("1 month").tag(30)
                Text("3 months").tag(90)
                Text("1 year").tag(365)
                Text("Forever").tag(0)
            }
            Picker("Keep at most", selection: $maxEntries) {
                ForEach([100, 500, 1000, 5000], id: \.self) { Text("\($0) items").tag($0) }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Ignored apps (bundle IDs)")
                    Spacer()
                    Button("Add App…", action: addApp)
                        .controlSize(.small)
                    Button("Restore Defaults") {
                        excludedApps = ClipboardRules.defaultExcludedApps.joined(separator: "\n")
                    }
                    .controlSize(.small)
                }
                TextEditor(text: $excludedApps)
                    .font(.system(.body, design: .monospaced))
                    .frame(height: 80)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
            }
            PermissionRow(permission: .accessibility)
        } header: {
            Text("Clipboard History")
        } footer: {
            SettingsFooter("Stored only on this Mac. In clipboard history, ⌘1–⌘9 paste the first nine items. Passwords and items marked private by apps are never recorded; pinned items are kept until you delete them.")
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        let current = excludedApps.components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard !current.contains(id) else { return }
        excludedApps = (current + [id]).joined(separator: "\n")
    }
}

private struct WebResultsSettingsSection: View {
    @AppStorage(Preferences.Key.agentWebAccess) private var agentWebAccess = false
    @AppStorage(Preferences.Key.webResultsProvider) private var providerID = ""
    @AppStorage(Preferences.Key.searxngEndpoint) private var endpoint = ""
    @AppStorage(Preferences.Key.googleSearchEngineID) private var engineID = ""
    @State private var apiKey = ""

    private var provider: WebResultsProvider? { WebResultsProvider(rawValue: providerID) }

    var body: some View {
        Section {
            Picker("Show results from", selection: $providerID) {
                Text("Off").tag("")
                ForEach(WebResultsProvider.allCases) { provider in
                    Text(provider.name).tag(provider.id)
                }
            }
            Toggle("Allow AI web search and page reading", isOn: $agentWebAccess)
            if let provider {
                if provider.needsEndpoint {
                    TextField("Instance URL", text: $endpoint, prompt: Text("https://searx.example.org"))
                }
                SecureField(provider.needsAPIKey ? "API key" : "API key (optional)", text: $apiKey)
                if provider.needsEngineID {
                    TextField("Search engine ID (cx)", text: $engineID)
                }
                if let link = Self.signUpURL(provider) {
                    Link("Get a \(provider.name) API key…", destination: link)
                        .font(.caption)
                }
            }
        } header: {
            Text("Web Results")
        } footer: {
            SettingsFooter("Shows result titles and snippets in the Web scope using your own API key, stored in the Keychain. AI web access is separately off by default: when enabled, Chat and Quick AI can send queries to this provider and read public HTTPS pages directly. Queries and page content may be sent to your selected AI provider. Page reading does not use browser cookies or sign-ins.")
        }
        .onAppear(perform: loadKey)
        .onChange(of: providerID) {
            loadKey()
            WebSearchService.shared.resultsSettingsChanged()
        }
        .onChange(of: apiKey) {
            guard let provider else { return }
            let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            Keychain().set(trimmed, for: provider.keychainAccount)
            WebSearchService.shared.resultsSettingsChanged()
        }
        .onChange(of: endpoint) { WebSearchService.shared.resultsSettingsChanged() }
        .onChange(of: engineID) { WebSearchService.shared.resultsSettingsChanged() }
    }

    private func loadKey() {
        apiKey = provider.flatMap { Keychain().string(for: $0.keychainAccount) } ?? ""
    }

    private static func signUpURL(_ provider: WebResultsProvider) -> URL? {
        switch provider {
        case .brave: URL(string: "https://api-dashboard.search.brave.com/")
        case .kagi: URL(string: "https://kagi.com/settings?p=api")
        case .searxng: URL(string: "https://docs.searxng.org/admin/settings/settings_search.html")
        case .google: URL(string: "https://developers.google.com/custom-search/v1/introduction")
        }
    }
}

private struct ScopeRow: View {
    let scope: SearchScope
    @AppStorage private var keyword: String

    init(scope: SearchScope) {
        self.scope = scope
        _keyword = AppStorage(wrappedValue: scope.defaultKeyword ?? "", Preferences.Key.scopeKeyword(scope.id))
    }

    var body: some View {
        HStack {
            Label(scope.title, systemImage: scope.symbolName)
            Spacer()
            TextField("Keyword", text: $keyword, prompt: Text("—"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 70)
            KeyboardShortcuts.Recorder(for: .scope(scope))
                .frame(width: 130, alignment: .leading)
        }
    }
}

// MARK: - Aliases

struct AliasSettingsView: View {
    let model: LauncherModel
    /// Rows shown on this visit: aliased items plus ones just added. A row stays while its field is
    /// cleared mid-edit and goes away with its remove button (or next visit, if left empty).
    @State private var keys: [String] = []
    @State private var picking = false
    @FocusState private var focusedKey: String?

    var body: some View {
        SettingsForm(pane: .aliases) {
            Section {
                if keys.isEmpty {
                    Text("No aliases yet. Add one below, or select an item in the launcher and choose Set Alias… from its actions (⌘K).")
                        .foregroundStyle(.secondary)
                }
                ForEach(keys, id: \.self) { key in
                    HStack(spacing: 8) {
                        if let item = model.rootItem(withKey: key) {
                            ItemLabel(item: item)
                        } else {
                            Label("Not in search", systemImage: "questionmark.square.dashed")
                                .foregroundStyle(.secondary)
                                .help("This item is no longer in the root search (for example, an uninstalled app or a hidden bookmark): \(key)")
                        }
                        Spacer()
                        if let other = sharedAlias(for: key) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .help("\(other) has the same alias")
                        }
                        AliasField(key: key, ranking: model.ranking, focus: $focusedKey)
                        Button { remove(key) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("Remove Alias")
                    }
                }
                HStack {
                    Spacer()
                    Button("Add Alias…") { picking = true }
                        .popover(isPresented: $picking, arrowEdge: .bottom) {
                            ItemPicker(items: model.allItems, excluded: Set(keys)) { item in
                                picking = false
                                add(item.stableKey)
                            }
                        }
                }
            } header: {
                Text("Aliases")
            } footer: {
                SettingsFooter("Typing an alias in the launcher puts its item first; for example, give Safari “sf”. Any app, command, script, shortcut, AI command or bookmark in the root search can have one.")
            }
        }
        .onAppear {
            load()
            takeRequest()
        }
        .onChange(of: model.aliasRequest) { takeRequest() }
    }

    private func title(of key: String) -> String {
        model.rootItem(withKey: key)?.title ?? key
    }

    private func load() {
        let titles = Dictionary(model.allItems.map { ($0.stableKey, $0.title) }, uniquingKeysWith: { first, _ in first })
        keys = model.ranking.aliases.aliases.keys.sorted {
            (titles[$0] ?? $0).localizedStandardCompare(titles[$1] ?? $1) == .orderedAscending
        }
    }

    /// Adds the item the launcher's Set Alias… action asked for.
    private func takeRequest() {
        guard let key = model.aliasRequest else { return }
        model.aliasRequest = nil
        add(key)
    }

    private func add(_ key: String) {
        if !keys.contains(key) { keys.append(key) }
        Task { @MainActor in
            // Wait for the popover to close and the new row to appear before focusing it.
            try? await Task.sleep(for: .milliseconds(150))
            focusedKey = key
        }
    }

    private func remove(_ key: String) {
        model.ranking.setAlias(nil, for: key)
        keys.removeAll { $0 == key }
    }

    /// The title of another item with the same alias, if any.
    private func sharedAlias(for key: String) -> String? {
        guard let alias = model.ranking.alias(for: key)?.lowercased() else { return nil }
        let other = model.ranking.aliases.aliases.first { $0.key != key && $0.value.lowercased() == alias }
        return other.map { title(of: $0.key) }
    }
}

/// Edits one alias, keeping the typed text (including a trailing space) while saving the trimmed value.
private struct AliasField: View {
    let key: String
    let ranking: RankingStore
    var focus: FocusState<String?>.Binding
    @State private var text = ""

    var body: some View {
        TextField("Alias", text: $text, prompt: Text("alias"))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(width: 120)
            .focused(focus, equals: key)
            .onAppear { text = ranking.alias(for: key) ?? "" }
            .onChange(of: text) {
                if text.trimmingCharacters(in: .whitespacesAndNewlines) != ranking.alias(for: key) ?? "" {
                    ranking.setAlias(text, for: key)
                }
            }
    }
}
