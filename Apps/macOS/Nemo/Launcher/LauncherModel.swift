import AppKit
import SwiftUI
import Observation
import OSLog
import NemoAI
import NemoCore

/// The focused value in a result's detail pane, tied to the result so a new selection drops it.
private struct DetailFocus {
    let itemID: String
    var index: Int
}

struct LauncherAction: Identifiable {
    let id: String
    let title: String
    let symbol: String
    var shortcut: String?
    let perform: @MainActor () -> Void
}

/// State and behavior of the launcher's root search view.
@MainActor
@Observable
final class LauncherModel {
    static let suggestedCommands: [SystemCommand] = [.openSettings, .lockScreen, .sleep, .toggleDarkMode, .emptyTrash]

    var query = "" {
        didSet { if query != oldValue, !isSettingQuery { queryChanged() } }
    }
    private(set) var sections: [ResultSection] = []
    /// Inline calculator answer shown above the results; it takes selection index 0 when present.
    private(set) var calculation: CalculatorResult?
    /// The focused scope (Files, Web, …); `nil` is the root search.
    private(set) var activeScope: SearchScope?
    /// A scope provider is still working on the current query.
    private(set) var isSearching = false
    private(set) var completion: String?
    var selectedIndex = 0 {
        didSet {
            if selectedIndex != oldValue {
                detailFocus = nil
                selectionChanged()
            }
        }
    }
    /// Keyboard focus inside the selected result's detail pane; `nil` while the list has focus.
    private var detailFocus: DetailFocus?
    var isShowingActions = false {
        didSet { actionIndex = 0 }
    }
    var actionIndex = 0

    let ranking: RankingStore
    @ObservationIgnored var calculator: any CalculatorEngine = SwiftCalculator()
    @ObservationIgnored var currencyRates: () -> CurrencyRates? = { nil }
    @ObservationIgnored var willShow: () -> Void = {}
    /// Root items with search fields pre-normalized; rebuilt only when the catalog changes.
    @ObservationIgnored private var searchIndex = SearchIndex()
    var allItems: [SearchItem] { searchIndex.items }
    @ObservationIgnored private(set) var scopeProviders: [String: any ScopeProvider] = [:]
    @ObservationIgnored private var scopeTask: Task<Void, Never>?
    @ObservationIgnored private var isSettingQuery = false
    @ObservationIgnored var hidePanel: () -> Void = {}
    @ObservationIgnored var openSettings: () -> Void = {}
    @ObservationIgnored var openSettingsPane: (SettingsPane) -> Void = { _ in }
    @ObservationIgnored var openChat: () -> Void = {}
    @ObservationIgnored var runAICommand: (String) -> Bool = { _ in false }
    /// Called after favorites change so other views (Settings) can refresh.
    @ObservationIgnored var favoritesChanged: () -> Void = {}
    @ObservationIgnored var quickLook: (URL) -> Void = { _ in }
    /// Stable key of an item whose alias the launcher asked Settings › Aliases to edit.
    var aliasRequest: String?
    @ObservationIgnored var selectionChanged: () -> Void = {}
    @ObservationIgnored private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Launcher")

    init(ranking: RankingStore) {
        self.ranking = ranking
    }

    /// All result rows in display order, excluding the calculator card.
    var results: [SearchResult] { sections.flatMap(\.results) }

    var scopes: [SearchScope] {
        scopeProviders.values.map(\.scope).sorted { $0.title < $1.title }
    }

    private var resultOffset: Int { calculation == nil ? 0 : 1 }

    var isCalculationSelected: Bool { calculation != nil && selectedIndex == 0 }

    var selectedResult: SearchResult? {
        let index = selectedIndex - resultOffset
        return results.indices.contains(index) ? results[index] : nil
    }

    /// Selection index of the result at `index` in `results`.
    func rowIndex(ofResult index: Int) -> Int { index + resultOffset }

    /// View identity of a result row: its section and position, which is unique even when titles or items repeat.
    static func rowID(section: Int, index: Int) -> String { "\(section).\(index)" }

    /// View identity of the selected result row; `nil` while the calculator card or nothing is selected.
    var selectedRowID: String? {
        var remaining = selectedIndex - resultOffset
        guard remaining >= 0 else { return nil }
        for (section, group) in sections.enumerated() {
            if remaining < group.results.count { return Self.rowID(section: section, index: remaining) }
            remaining -= group.results.count
        }
        return nil
    }

    private var rowCount: Int { results.count + resultOffset }

    /// The portion of the completion beyond what the user typed.
    var completionSuffix: String? {
        guard let completion, completion.count > query.count,
              completion.lowercased().hasPrefix(query.lowercased()) else { return nil }
        return String(completion.dropFirst(query.count))
    }

    func setItems(_ items: [SearchItem]) {
        searchIndex = SearchIndex(items)
        refresh(keepSelection: true)
    }

    func register(_ provider: any ScopeProvider) {
        scopeProviders[provider.scope.id] = provider
    }

    private func queryChanged() {
        if activeScope == nil, scopeProviders[SearchScope.shell.id] != nil, let command = ShellPrefix.command(in: query) {
            enterScope(SearchScope.shell.id, query: command)
            return
        }
        if activeScope == nil, scopeProviders[SearchScope.dictionary.id] != nil, Preferences.scopeEnabled(.dictionary),
           let word = DictionaryQuery.word(in: query) {
            enterScope(SearchScope.dictionary.id, query: word)
            return
        }
        // Scope keywords only take effect on Tab or ↵, so Space after "cc" stays plain text.
        refresh()
    }

    private func scopeKeywords() -> [String: String] {
        Dictionary(uniqueKeysWithValues: scopeProviders.values.map { ($0.scope.id, Preferences.keyword(for: $0.scope)) })
    }

    func refresh(keepSelection: Bool = false) {
        let previousKey = selectedResult?.id
        scopeTask?.cancel()
        isShowingActions = false
        if !keepSelection { detailFocus = nil }
        if let activeScope {
            calculation = nil
            completion = nil
            refreshScope(activeScope, keepSelection: keepSelection, previousKey: previousKey)
            return
        }

        let trimmed = query.trimmingCharacters(in: .whitespaces)
        calculation = trimmed.isEmpty ? nil : calculator.evaluate(trimmed, context: CalculatorContext(rates: currencyRates()))
        var sections: [ResultSection]
        if trimmed.isEmpty {
            let favorites = Preferences.favorites.resolve(in: allItems)
            let favoriteKeys = Set(favorites.map(\.stableKey))
            let recents = SearchEngine.recents(in: allItems, state: ranking.state, limit: SearchRanking.resultsLimit)
                .filter { !favoriteKeys.contains($0.id) }
            sections = favorites.isEmpty ? [] : [ResultSection("Favorites", items: favorites)]
            if recents.isEmpty {
                let byKey = Dictionary(allItems.map { ($0.stableKey, $0) }, uniquingKeysWith: { first, _ in first })
                let suggestions = Self.suggestedCommands.compactMap { byKey[$0.stableKey] }.filter { !favoriteKeys.contains($0.stableKey) }
                sections.append(ResultSection("Suggestions", items: suggestions))
            } else {
                sections.append(ResultSection("Recent", results: recents))
            }
            sections.removeAll { $0.results.isEmpty }
            completion = nil
        } else {
            let results = SearchEngine.search(query, in: searchIndex, aliases: ranking.aliases.aliases, state: ranking.state)
            sections = results.isEmpty ? [] : [ResultSection("Results", results: results)]
            if case .active(let bang, let bangQuery) = WebSearchService.shared.catalog.parse(query), !bangQuery.isEmpty {
                sections.insert(ResultSection("Web", items: [bang.searchItem(for: bangQuery)]), at: 0)
            }
            sections.append(ResultSection("Use “\(trimmed)” with…", items: fallbackItems(for: trimmed)))
            completion = SearchRanking.sharedCompletion(query: query, candidates: results.compactMap(\.ranking))
        }
        apply(sections, keepSelection: keepSelection, previousKey: previousKey)
    }

    private func fallbackItems(for query: String) -> [SearchItem] {
        var items: [SearchItem] = []
        if let url = WebSearch.url(from: query) {
            items.append(WebScopeProvider.openURLItem(url, title: query))
        }
        items.append(Preferences.webSearchEngine.searchItem(for: query))
        items += scopes.filter(\.offersFallback).map { $0.fallbackItem(for: query) }
        return items
    }

    private func refreshScope(_ scope: SearchScope, keepSelection: Bool, previousKey: String?) {
        guard let provider = scopeProviders[scope.id] else {
            apply([], keepSelection: false, previousKey: nil)
            return
        }
        let query = query
        isSearching = true
        let updates = provider.searchUpdates(query)
        scopeTask = Task { [weak self] in
            var isFirst = true
            for await sections in updates {
                guard let self, !Task.isCancelled, self.query == query, self.activeScope == scope else { return }
                let keep = isFirst ? keepSelection : true
                let key = isFirst ? previousKey : self.selectedResult?.id
                self.apply(sections.filter { !$0.results.isEmpty }, keepSelection: keep, previousKey: key)
                isFirst = false
            }
        }
    }

    private func apply(_ sections: [ResultSection], keepSelection: Bool, previousKey: String?) {
        isSearching = false
        self.sections = sections
        defer { selectionChanged() }
        if keepSelection, let previousKey, let index = results.firstIndex(where: { $0.id == previousKey }) {
            selectedIndex = rowIndex(ofResult: index)
        } else {
            selectedIndex = 0
        }
        selectedIndex = min(selectedIndex, max(rowCount - 1, 0))
    }

    /// Sets the query without the keyword check and refreshes once. Assigning `query` from code reached through
    /// its own `didSet` does not re-trigger observers, so programmatic changes always go through here.
    private func setQuery(_ newValue: String) {
        isSettingQuery = true
        query = newValue
        isSettingQuery = false
        refresh()
    }

    /// Clears the query and returns to the root search.
    func reset() {
        activeScope = nil
        setQuery("")
    }

    /// Shows `query`, in `scopeID` when it names a registered scope, otherwise at the root.
    func start(query: String, scopeID: String?) {
        if let scopeID, scopeProviders[scopeID] != nil {
            enterScope(scopeID, query: query)
            return
        }
        activeScope = nil
        if self.query == query { refresh() } else { self.query = query }
    }

    /// `start` for a `nemo://` link, which never stages a shell command (see `DeepLink.safeSearch`).
    func startFromLink(query: String, scopeID: String?) {
        let safe = DeepLink.safeSearch(query: query, scope: scopeID, scopeKeywords: scopeKeywords())
        start(query: safe.query, scopeID: safe.scope)
    }


    func enterScope(_ id: String, query: String = "") {
        guard let provider = scopeProviders[id] else { return }
        if activeScope != provider.scope {
            activeScope = provider.scope
            sections = []
        }
        setQuery(query)
    }

    /// Enters scope `id` and hands it `query` to act on (Quick AI asks it); otherwise shows the scope's results for it.
    func submitToScope(_ id: String, query: String) {
        guard let provider = scopeProviders[id] else { return }
        enterScope(id)
        if !provider.submit(query, context: actionContext) {
            setQuery(query)
        }
    }

    /// The active scope's footer status (Quick AI's model).
    var footerStatus: LauncherAction? {
        guard let activeScope else { return nil }
        return scopeProviders[activeScope.id]?.footerStatus(context: actionContext)
    }

    /// Whether the active scope's detail pane replaces the result list.
    var detailFillsPanel: Bool {
        guard let activeScope else { return false }
        return scopeProviders[activeScope.id]?.detailFillsPanel ?? false
    }

    /// Leaves the active scope. Returns `false` when already at the root.
    @discardableResult
    func exitScope() -> Bool {
        guard activeScope != nil else { return false }
        activeScope = nil
        setQuery("")
        return true
    }

    // MARK: Navigation

    /// Columns of the active scope's tile grid, or `nil` for a list.
    var gridColumns: Int? {
        guard calculation == nil, let activeScope else { return nil }
        return scopeProviders[activeScope.id]?.gridColumns
    }

    /// Moves the selection within a tile grid; returns `false` when results are a list (or the action panel is open).
    func moveInGrid(_ direction: GridNavigation.Direction) -> Bool {
        guard let columns = gridColumns, !isShowingActions else { return false }
        let grid = GridNavigation(sectionCounts: sections.map(\.results.count), columns: columns)
        selectedIndex = grid.move(from: selectedIndex, direction)
        return true
    }

    func moveSelection(by delta: Int) {
        if isShowingActions {
            let count = actions.count
            guard count > 0 else { return }
            actionIndex = (actionIndex + delta + count) % count
            return
        }
        if let index = detailFocusIndex {
            detailFocus?.index = min(max(index + delta, 0), detailFields.count - 1)
            return
        }
        guard rowCount > 0 else { return }
        selectedIndex = min(max(selectedIndex + delta, 0), rowCount - 1)
    }

    /// Tab: enters the scope named by the typed keyword (`cc`, or `cc john` to carry the rest along) or the
    /// selected row, otherwise accepts the completion.
    func handleTab() -> Bool {
        if unfocusDetail() || focusDetail() { return true }
        if activeScope == nil, !isShowingActions {
            let keywords = scopeKeywords()
            if let id = ScopeKeyword.exact(query, keywords: keywords) {
                enterScope(id)
                return true
            }
            if let match = ScopeKeyword.match(query, keywords: keywords) {
                enterScope(match.scopeID, query: match.remainder)
                return true
            }
        }
        if !isShowingActions, let item = selectedResult?.item, case .scope = item.target {
            open(item)
            return true
        }
        if acceptCompletion() { return true }
        // Like Raycast, Tab on a plain root query asks AI.
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if activeScope == nil, !isShowingActions, !trimmed.isEmpty, scopeProviders[SearchScope.ai.id] != nil {
            submitToScope(SearchScope.ai.id, query: trimmed)
            return true
        }
        return false
    }

    /// Moves keyboard focus into the selected result's detail pane (a contact's values).
    @discardableResult
    func focusDetail() -> Bool {
        guard !isShowingActions, let id = selectedResult?.id, !detailFields.isEmpty else { return false }
        if detailFocusIndex == nil { detailFocus = DetailFocus(itemID: id, index: 0) }
        return true
    }

    /// Returns keyboard focus to the result list; `false` when it already has it.
    @discardableResult
    func unfocusDetail() -> Bool {
        guard !isShowingActions, detailFocusIndex != nil else { return false }
        detailFocus = nil
        return true
    }

    /// Index of the focused detail field, kept within the current fields.
    var detailFocusIndex: Int? {
        guard let detailFocus, detailFocus.itemID == selectedResult?.id else { return nil }
        let count = detailFields.count
        return count > 0 ? min(detailFocus.index, count - 1) : nil
    }

    private var focusedDetailField: DetailField? {
        guard let index = detailFocusIndex else { return nil }
        let fields = detailFields
        return fields.indices.contains(index) ? fields[index] : nil
    }

    private var detailFields: [DetailField] {
        guard !detailFillsPanel, let activeScope, let provider = scopeProviders[activeScope.id],
              let item = selectedResult?.item else { return [] }
        return provider.detailFields(for: item)
    }

    func acceptCompletion() -> Bool {
        guard let completion, completionSuffix != nil else { return false }
        query = completion
        return true
    }

    func activateSelection() {
        if isShowingActions {
            let actions = actions
            guard actions.indices.contains(actionIndex) else { return }
            // Read the choice first: closing the panel resets `actionIndex`.
            let action = actions[actionIndex]
            isShowingActions = false
            action.perform()
            return
        }
        if isCalculationSelected, let calculation {
            copy(calculation.copyValue)
            return
        }
        if let field = focusedDetailField {
            copyField(field)
            return
        }
        guard let item = selectedResult?.item else { return }
        open(item)
    }

    func toggleActions() {
        guard selectedResult != nil || isCalculationSelected else { return }
        isShowingActions.toggle()
    }

    /// Handles Esc. Returns `false` when the panel should close.
    func handleEscape() -> Bool {
        if isShowingActions {
            isShowingActions = false
            return true
        }
        if unfocusDetail() { return true }
        if !query.isEmpty {
            query = ""
            return true
        }
        return exitScope()
    }

    // MARK: Actions

    private var actionContext: ScopeActionContext {
        ScopeActionContext(
            open: { [weak self] in self?.openURL($0) },
            copy: { [weak self] in self?.copy($0) },
            close: { [weak self] in
                self?.hidePanel()
                self?.reset()
            },
            refresh: { [weak self] in self?.refresh(keepSelection: true) },
            setQuery: { [weak self] in self?.setQuery($0) }
        )
    }

    /// The active scope's detail pane for the selected result.
    var selectedDetail: AnyView? {
        guard let scope = activeScope, let provider = scopeProviders[scope.id],
              let item = selectedResult?.item else { return nil }
        return provider.detail(for: item, context: actionContext)
    }

    /// Title of `actions.first`, without building every action (some query LaunchServices).
    var primaryActionTitle: String? {
        if isCalculationSelected, calculation != nil { return "Copy Answer" }
        guard let item = selectedResult?.item else { return nil }
        if let field = focusedDetailField { return "Copy \(field.kind)" }
        let provider = activeScope.flatMap { scopeProviders[$0.id] }
        return provider?.primaryActionTitle(for: item) ?? primaryTitle(for: item)
    }

    var actions: [LauncherAction] {
        if isCalculationSelected, let calculation { return calculatorActions(calculation) }
        guard let item = selectedResult?.item else { return [] }
        let provider = activeScope.flatMap { scopeProviders[$0.id] }
        let title = provider?.primaryActionTitle(for: item) ?? primaryTitle(for: item)
        var actions = [LauncherAction(id: "open", title: title, symbol: "return", shortcut: "↵") { [weak self] in
            self?.open(item)
        }]
        if let provider {
            actions += provider.actions(for: item, context: actionContext)
        }
        if let path = filePath(of: item) {
            actions.append(LauncherAction(id: "reveal", title: "Show in Finder", symbol: "folder", shortcut: "⌘↵") { [weak self] in
                self?.reveal(item, path: path)
            })
            actions.append(LauncherAction(id: "quickLook", title: "Quick Look", symbol: "eye", shortcut: "⌘Y") { [weak self] in
                self?.quickLook(URL(filePath: path))
            })
            if case .file = item.target {
                actions += openWithActions(path: path)
                actions.append(LauncherAction(id: "openTerminal", title: "Open in \(TerminalLauncher.preferred.name)", symbol: "terminal", shortcut: "⌘T") { [weak self] in
                    self?.hidePanel()
                    TerminalLauncher.open(path)
                })
            }
            actions.append(LauncherAction(id: "copyPath", title: "Copy Path", symbol: "doc.on.doc", shortcut: "⇧⌘C") { [weak self] in
                self?.copy(path)
            })
            actions.append(LauncherAction(id: "copyFile", title: "Copy File", symbol: "doc.on.clipboard", shortcut: "⌥⌘C") { [weak self] in
                self?.copyFile(path)
            })
            if case .file = item.target {
                actions.append(LauncherAction(id: "trash", title: "Move to Trash", symbol: "trash", shortcut: "⌃X") { [weak self] in
                    self?.trash(path)
                })
            }
        }
        if item.source == .browser, case .url(let url) = item.target {
            actions += browserActions(for: item, url: url)
        }
        if activeScope != .clipboard {
            actions.append(LauncherAction(id: "copyName", title: "Copy Name", symbol: "textformat", shortcut: "⇧⌘N") { [weak self] in
                self?.copy(item.title)
            })
        }
        if activeScope == nil, isRootItem(item) {
            let isFavorite = Preferences.favorites.contains(item.stableKey)
            actions.append(LauncherAction(id: "favorite", title: isFavorite ? "Remove from Favorites" : "Add to Favorites",
                                          symbol: isFavorite ? "star.slash" : "star", shortcut: "⇧⌘F") { [weak self] in
                self?.toggleFavorite(item)
            })
            actions.append(LauncherAction(id: "assignHotkey", title: "Assign Hotkey…", symbol: "keyboard") { [weak self] in
                guard let self else { return }
                if !Preferences.itemHotkeys.contains(item.stableKey) { Preferences.itemHotkeys.append(item.stableKey) }
                self.favoritesChanged()
                self.hidePanel()
                self.openSettingsPane(.favorites)
            })
            let hasAlias = ranking.alias(for: item.stableKey) != nil
            actions.append(LauncherAction(id: "setAlias", title: hasAlias ? "Edit Alias…" : "Set Alias…", symbol: "character.cursor.ibeam") { [weak self] in
                guard let self else { return }
                self.aliasRequest = item.stableKey
                self.hidePanel()
                self.openSettingsPane(.aliases)
            })
        }
        if ranking.hasHistory(item) {
            actions.append(LauncherAction(id: "resetRanking", title: "Reset Ranking", symbol: "arrow.counterclockwise") { [weak self] in
                self?.ranking.reset(item)
                self?.refresh(keepSelection: true)
            })
        }
        if let field = focusedDetailField {
            // The focused value's actions come first and take over ↵ (and ⌘↵) from the result's own.
            let fieldActions = detailFieldActions(field)
            let taken = Set(fieldActions.compactMap(\.shortcut))
            return fieldActions + actions.map { action in
                var action = action
                if let shortcut = action.shortcut, taken.contains(shortcut) { action.shortcut = nil }
                return action
            }
        }
        return actions
    }

    private func detailFieldActions(_ field: DetailField) -> [LauncherAction] {
        var actions = [LauncherAction(id: "copyField", title: "Copy \(field.kind)", symbol: "doc.on.doc", shortcut: "↵") { [weak self] in
            self?.copyField(field)
        }]
        if let link = field.link {
            actions.append(LauncherAction(id: "openField", title: field.openTitle, symbol: field.symbol, shortcut: "⌘↵") { [weak self] in
                self?.openURL(link)
            })
        }
        return actions
    }

    private func copyField(_ field: DetailField) {
        copy(field.value)
        HUD.show("Copied \(field.kind)")
    }

    private func browserActions(for item: SearchItem, url: String) -> [LauncherAction] {
        var actions: [LauncherAction] = []
        if let link = URL(string: url), let source = BrowserDataStore.shared.browser(for: item),
           let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: link), defaultApp != source.app {
            let name = FileManager.default.displayName(atPath: defaultApp.path(percentEncoded: false)).replacingOccurrences(of: ".app", with: "")
            actions.append(LauncherAction(id: "openDefault", title: "Open in \(name)", symbol: "safari", shortcut: "⌘O") { [weak self] in
                self?.hidePanel()
                NSWorkspace.shared.open(link)
            })
        }
        actions.append(LauncherAction(id: "copyURL", title: "Copy URL", symbol: "link", shortcut: "⇧⌘C") { [weak self] in
            self?.copy(url)
        })
        actions.append(LauncherAction(id: "copyMarkdown", title: "Copy as Markdown Link", symbol: "text.badge.plus", shortcut: "⌥⌘C") { [weak self] in
            let title = item.title.replacingOccurrences(of: "]", with: "\\]")
            self?.copy("[\(title)](\(url))")
        })
        return actions
    }

    private func calculatorActions(_ calculation: CalculatorResult) -> [LauncherAction] {
        [
            LauncherAction(id: "copyAnswer", title: "Copy Answer", symbol: "doc.on.doc", shortcut: "↵") { [weak self] in
                self?.copy(calculation.copyValue)
            },
            LauncherAction(id: "copyFormatted", title: "Copy Formatted Answer", symbol: "textformat.123", shortcut: "⇧⌘C") { [weak self] in
                self?.copy(calculation.output)
            },
            LauncherAction(id: "copyExpression", title: "Copy Expression", symbol: "function", shortcut: "⇧⌘E") { [weak self] in
                self?.copy(calculation.input)
            },
            LauncherAction(id: "copyEquation", title: "Copy Equation", symbol: "equal") { [weak self] in
                self?.copy("\(calculation.input) = \(calculation.output)")
            },
        ]
    }

    private func isRootItem(_ item: SearchItem) -> Bool {
        allItems.contains { $0.stableKey == item.stableKey }
    }

    func toggleFavorite(_ item: SearchItem) {
        var favorites = Preferences.favorites
        favorites.toggle(item.stableKey)
        Preferences.favorites = favorites
        HUD.show(favorites.contains(item.stableKey) ? "Added to Favorites" : "Removed from Favorites")
        favoritesChanged()
        refresh(keepSelection: true)
    }

    private var numberedShortcutsActive: Bool {
        guard let activeScope, !isShowingActions else { return false }
        return scopeProviders[activeScope.id]?.numberedShortcuts ?? false
    }

    /// `⌘1`…`⌘9` for the first nine results when the active scope supports quick activation.
    func quickKey(forResult index: Int) -> String? {
        guard index < 9, numberedShortcutsActive else { return nil }
        return "⌘\(index + 1)"
    }

    /// Runs the selected result's action whose shortcut label (e.g. `⇧⌘C`) is `shortcut`.
    func performShortcut(_ shortcut: String) -> Bool {
        if numberedShortcutsActive, shortcut.count == 2, shortcut.hasPrefix("⌘"),
           let number = Int(shortcut.dropFirst()), (1...9).contains(number) {
            guard results.indices.contains(number - 1) else { NSSound.beep(); return true }
            selectedIndex = rowIndex(ofResult: number - 1)
            open(results[number - 1].item)
            return true
        }
        guard let action = actions.first(where: { $0.shortcut == shortcut }) else { return false }
        isShowingActions = false
        action.perform()
        return true
    }

    /// ⌘J: the selected result's own ⌘J action (joining a meeting) if it has one, else Quick AI's
    /// "Continue in Chat", else a plain AI Chat window.
    func openChatShortcut() {
        if performShortcut("⌘J") { return }
        if let action = actions.first(where: { $0.id == "continueInChat" }) {
            isShowingActions = false
            action.perform()
            return
        }
        hidePanel()
        openChat()
    }

    private func primaryTitle(for item: SearchItem) -> String {
        switch item.target {
        case .application: "Open Application"
        case .file: "Open"
        case .url:
            switch item.subtype {
            case .systemCommand: "Open Settings Pane"
            case .directSearch: "Search"
            case .contact: "Open in Contacts"
            case .event: "Open in Calendar"
            case .reminder: "Open in Reminders"
            case .openTab: "Switch to Tab"
            case .bookmark, .history: BrowserDataStore.shared.browser(for: item).map { "Open in \($0.definition.name)" } ?? "Open URL"
            default: "Open URL"
            }
        case .command: "Run Command"
        case .scope: item.subtype == .directSearch ? "Search" : "Open Command"
        }
    }

    private func filePath(of item: SearchItem) -> String? {
        switch item.target {
        case .application(let path), .file(let path): path
        default: nil
        }
    }

    func open(_ item: SearchItem) {
        let typed = query
        if case .scope(let id, let scopeQuery) = item.target {
            if allItems.contains(where: { $0.stableKey == item.stableKey }) {
                ranking.recordLaunch(item, query: typed)
            }
            if item.stableKey.hasPrefix("fallback.") {
                submitToScope(id, query: scopeQuery)
            } else {
                enterScope(id, query: scopeQuery)
            }
            return
        }
        if let scope = activeScope, let provider = scopeProviders[scope.id], provider.activate(item, context: actionContext) {
            return
        }
        WebSearchService.shared.recordUse(of: item)
        hidePanel()
        guard performTarget(item) else { return }

        if activeScope == nil, isRootItem(item) {
            ranking.recordLaunch(item, query: typed)
        }
        reset()
    }

    /// Launches a root item from its global hotkey, leaving the launcher's state alone.
    func launchFromHotkey(_ item: SearchItem) {
        WebSearchService.shared.recordUse(of: item)
        hidePanel()
        guard performTarget(item) else { return }
        ranking.recordLaunch(item, query: "")
    }

    /// The root item with `stableKey`, if it still exists.
    func rootItem(withKey stableKey: String) -> SearchItem? {
        searchIndex.item(withKey: stableKey)
    }

    /// Opens or runs `item` by its target. Returns `false` when it was cancelled or couldn't run.
    @discardableResult
    private func performTarget(_ item: SearchItem) -> Bool {
        switch item.target {
        case .application(let path):
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: URL(filePath: path), configuration: configuration) { [logger] _, error in
                if let error {
                    logger.error("Failed to open \(path, privacy: .private): \(error.localizedDescription, privacy: .public)")
                }
            }
        case .file(let path):
            NSWorkspace.shared.open(URL(filePath: path))
        case .url(let string):
            if BrowserDataStore.shared.open(item) { return true }
            guard let url = URL(string: string) else { return false }
            NSWorkspace.shared.open(url)
        case .command(let id):
            if let aiID = AICommand.id(fromCommandID: id) { return runAICommand(aiID) }
            if ScriptCommandRunner.open(id: id) { return true }
            guard let command = SystemCommand(rawValue: id) else { return false }
            switch command {
            case .openSettings:
                openSettings()
            case .aiChat:
                openChat()
            case .quit:
                NSApp.terminate(nil)
            default:
                guard SystemCommandRunner.confirm(command) else { return false }
                SystemCommandRunner.run(command)
            }
        case .scope:
            break
        }
        return true
    }

    /// "Open with X" for up to three apps other than the default handler.
    private func openWithActions(path: String) -> [LauncherAction] {
        let url = URL(filePath: path)
        let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: url)
        return NSWorkspace.shared.urlsForApplications(toOpen: url)
            .filter { $0 != defaultApp }
            .prefix(3)
            .map { appURL in
                let name = FileManager.default.displayName(atPath: appURL.path(percentEncoded: false))
                    .replacingOccurrences(of: ".app", with: "")
                return LauncherAction(id: "openWith:\(appURL.path(percentEncoded: false))", title: "Open with \(name)", symbol: "arrow.up.forward.app") { [weak self] in
                    self?.hidePanel()
                    NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
                }
            }
    }

    private func copyFile(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([URL(filePath: path) as NSURL])
        hidePanel()
    }

    private func trash(_ path: String) {
        let alert = NSAlert()
        alert.messageText = "Move “\((path as NSString).lastPathComponent)” to the Trash?"
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try FileManager.default.trashItem(at: URL(filePath: path), resultingItemURL: nil)
            refresh(keepSelection: false)
        } catch {
            logger.error("Trash failed: \(error.localizedDescription, privacy: .public)")
            NSSound.beep()
        }
    }

    /// File URL of the selected result, for Quick Look.
    var selectedFileURL: URL? {
        guard let item = selectedResult?.item, let path = filePath(of: item) else { return nil }
        return URL(filePath: path)
    }

    private func reveal(_ item: SearchItem, path: String) {
        hidePanel()
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }

    /// Opens a link that came from item data (contact fields, invites, clipboard), refusing local files and
    /// unknown app schemes.
    private func openURL(_ string: String) {
        guard let url = URL(string: string), SafeURL.isAllowedExternal(url) else {
            logger.notice("Refused to open link with scheme \(URL(string: string)?.scheme ?? "none", privacy: .public)")
            NSSound.beep()
            return
        }
        hidePanel()
        NSWorkspace.shared.open(url)
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        hidePanel()
    }
}
