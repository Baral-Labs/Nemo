import KeyboardShortcuts
import SwiftUI
import NemoCore

extension Notification.Name {
    /// Posted when favorites or item hotkeys change outside the Settings window (launcher actions).
    static let favoritesChanged = Notification.Name("NemoFavoritesChanged")
}

// MARK: - Favorites & Hotkeys

struct FavoritesSettingsView: View {
    let model: LauncherModel
    @State private var favorites = Preferences.favorites
    @State private var hotkeyKeys = Preferences.itemHotkeys
    @State private var pickingFavorite = false
    @State private var pickingHotkey = false

    var body: some View {
        SettingsForm(pane: .favorites) {
            Section {
                let items = favorites.resolve(in: model.allItems)
                if items.isEmpty {
                    Text("No favorites yet. In the launcher, select an item and press ⇧⌘F.")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(items.enumerated()), id: \.element.stableKey) { index, item in
                    HStack(spacing: 8) {
                        ItemLabel(item: item)
                        Spacer()
                        Button { move(item, by: -1) } label: { Image(systemName: "chevron.up") }
                            .disabled(index == 0)
                            .help("Move Up")
                        Button { move(item, by: 1) } label: { Image(systemName: "chevron.down") }
                            .disabled(index == items.count - 1)
                            .help("Move Down")
                        Button { removeFavorite(item) } label: { Image(systemName: "minus.circle") }
                            .help("Remove from Favorites")
                    }
                    .buttonStyle(.borderless)
                }
                HStack {
                    Spacer()
                    Button("Add Favorite…") { pickingFavorite = true }
                        .popover(isPresented: $pickingFavorite, arrowEdge: .bottom) {
                            ItemPicker(items: model.allItems, excluded: Set(favorites.keys)) { item in
                                favorites.add(item.stableKey)
                                saveFavorites()
                                pickingFavorite = false
                            }
                        }
                }
            } header: {
                Text("Favorites")
            } footer: {
                SettingsFooter("Favorites appear first when the launcher opens with an empty search.")
            }

            Section {
                let entries = hotkeyKeys.map { key in (key, model.rootItem(withKey: key)) }
                if entries.isEmpty {
                    Text("No item hotkeys yet. Add an app, command, script or bookmark below, or choose Assign Hotkey… in the launcher's actions (⌘K).")
                        .foregroundStyle(.secondary)
                }
                ForEach(entries, id: \.0) { key, item in
                    HStack(spacing: 8) {
                        if let item {
                            ItemLabel(item: item)
                        } else {
                            // The app, script or command is gone (or not indexed yet); keep the row so the hotkey can be removed.
                            Image(systemName: "questionmark.square.dashed").frame(width: 18, height: 18)
                            Text(key).lineLimit(1).truncationMode(.middle)
                            Text("Not in search").foregroundStyle(.secondary)
                        }
                        Spacer()
                        KeyboardShortcuts.Recorder(for: .item(key))
                        Button { removeHotkey(key) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("Remove Hotkey")
                    }
                }
                HStack {
                    Spacer()
                    Button("Add Item…") { pickingHotkey = true }
                        .popover(isPresented: $pickingHotkey, arrowEdge: .bottom) {
                            ItemPicker(items: model.allItems, excluded: Set(hotkeyKeys)) { item in
                                hotkeyKeys.append(item.stableKey)
                                Preferences.itemHotkeys = hotkeyKeys
                                (NSApp.delegate as? AppDelegate)?.itemHotkeysChanged()
                                pickingHotkey = false
                            }
                        }
                }
            } header: {
                Text("Item Hotkeys")
            } footer: {
                SettingsFooter("A global hotkey opens the item from anywhere, without showing the launcher. Scope items open the launcher in that scope.")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .favoritesChanged)) { _ in reload() }
        .onAppear(perform: reload)
    }

    private func reload() {
        favorites = Preferences.favorites
        hotkeyKeys = Preferences.itemHotkeys
    }

    private func move(_ item: SearchItem, by delta: Int) {
        favorites.shift(item.stableKey, by: delta)
        saveFavorites()
    }

    private func removeFavorite(_ item: SearchItem) {
        favorites.remove(item.stableKey)
        saveFavorites()
    }

    private func saveFavorites() {
        Preferences.favorites = favorites
        model.refresh(keepSelection: true)
    }

    private func removeHotkey(_ key: String) {
        KeyboardShortcuts.reset(.item(key))
        hotkeyKeys.removeAll { $0 == key }
        Preferences.itemHotkeys = hotkeyKeys
        (NSApp.delegate as? AppDelegate)?.itemHotkeysChanged()
    }
}

struct ItemLabel: View {
    let item: SearchItem

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: IconCache.shared.icon(for: item))
                .resizable()
                .frame(width: 18, height: 18)
            Text(item.title).lineLimit(1)
            if let subtitle = item.subtitle, !subtitle.isEmpty {
                Text(subtitle).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
    }
}

/// Searchable list of root items for the "Add…" popovers.
struct ItemPicker: View {
    /// Sorted once when the popover opens rather than on every keystroke.
    private let candidates: [SearchItem]
    let choose: (SearchItem) -> Void
    @State private var query = ""

    init(items: [SearchItem], excluded: Set<String>, choose: @escaping (SearchItem) -> Void) {
        candidates = items.filter { !excluded.contains($0.stableKey) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        self.choose = choose
    }

    private var matches: [SearchItem] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return Array(candidates.prefix(200)) }
        return Array(candidates.lazy.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed) || ($0.subtitle?.localizedCaseInsensitiveContains(trimmed) ?? false)
        }.prefix(200))
    }

    var body: some View {
        VStack(spacing: 8) {
            TextField("Search apps, commands, scripts…", text: $query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if let first = matches.first { choose(first) } }
            List(matches, id: \.stableKey) { item in
                Button { choose(item) } label: {
                    ItemLabel(item: item).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
        }
        .padding(10)
        .frame(width: 360, height: 320)
    }
}

// MARK: - Shell

struct ShellSettingsView: View {
    @AppStorage(Preferences.Key.shellTimeoutSeconds) private var timeout = 30
    @AppStorage(Preferences.Key.shellHistoryLimit) private var historyLimit = 50
    @State private var historyCount = Preferences.shellHistory.commands.count

    var body: some View {
        SettingsForm(pane: .shell) {
            Section {
                LabeledContent("Shell", value: ShellRunner.shellPath)
                Picker("Stop commands after", selection: $timeout) {
                    Text("10 seconds").tag(10)
                    Text("30 seconds").tag(30)
                    Text("1 minute").tag(60)
                    Text("5 minutes").tag(300)
                    Text("Never").tag(0)
                }
            } header: {
                Text("Running")
            } footer: {
                SettingsFooter("Type > followed by a command in the launcher (or open the sh scope) and press ↵. Output appears beside the list; ⌘T reruns it in your terminal. Commands run in your login shell from your home folder, without input.")
            }
            Section {
                Picker("Remember", selection: $historyLimit) {
                    Text("Off").tag(0)
                    Text("20 commands").tag(20)
                    Text("50 commands").tag(50)
                    Text("200 commands").tag(200)
                }
                .onChange(of: historyLimit) {
                    var history = Preferences.shellHistory
                    history.limit = Preferences.shellHistoryLimit
                    Preferences.shellHistory = history
                    historyCount = history.commands.count
                }
                LabeledContent("\(historyCount) saved") {
                    Button("Clear History") {
                        var history = Preferences.shellHistory
                        history.clear()
                        Preferences.shellHistory = history
                        historyCount = 0
                    }
                    .disabled(historyCount == 0)
                }
            } header: {
                Text("History")
            } footer: {
                SettingsFooter("History is stored only on this Mac. Don't type secrets into commands you want forgotten.")
            }
        }
        .onAppear { historyCount = Preferences.shellHistory.commands.count }
    }
}
