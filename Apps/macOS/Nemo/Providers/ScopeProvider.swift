import SwiftUI
import NemoCore

struct ResultSection: Identifiable {
    let title: String
    var results: [SearchResult]

    var id: String { title }

    init(_ title: String, results: [SearchResult]) {
        self.title = title
        self.results = results
    }

    init(_ title: String, items: [SearchItem]) {
        self.init(title, results: items.map { SearchResult(item: $0) })
    }
}

/// Supplies results while the launcher is focused on one `SearchScope`.
@MainActor
protocol ScopeProvider: AnyObject {
    var scope: SearchScope { get }
    /// Provider-ordered sections for `query`; called again for every keystroke, so cancelled tasks should stop early.
    func search(_ query: String) async -> [ResultSection]
    /// Successive result sets for `query`, for providers that show fast results first and add slower ones
    /// (network suggestions) later. Defaults to a single `search(_:)`.
    func searchUpdates(_ query: String) -> AsyncStream<[ResultSection]>
    /// Extra actions for one of this provider's results, listed after the primary action.
    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction]
    /// A detail pane for the selected result; when non-nil the launcher shows the list beside it.
    func detail(for item: SearchItem, context: ScopeActionContext) -> AnyView?
    /// The detail pane's values in display order, which Tab or → focuses so ↑↓ pick one and ↵ copies it.
    /// The pane highlights the field at `\.detailFocusIndex`.
    func detailFields(for item: SearchItem) -> [DetailField]
    /// Handles activating one of this provider's results; return `false` to use the default for its target.
    func activate(_ item: SearchItem, context: ScopeActionContext) -> Bool
    /// Title of the primary (↵) action when the default for the item's target doesn't fit.
    func primaryActionTitle(for item: SearchItem) -> String?
    /// Column count when results show as a grid of tiles (emoji); `nil` shows the usual list.
    var gridColumns: Int? { get }
    /// ⌘1…⌘9 activate the first nine results (clipboard quick paste).
    var numberedShortcuts: Bool { get }
    /// The detail pane replaces the result list (Quick AI's transcript).
    var detailFillsPanel: Bool { get }
    /// Acts on `query` sent from the root search (its fallback row or Tab), after the scope is entered.
    /// Return `false` to just show the scope's results for `query`.
    func submit(_ query: String, context: ScopeActionContext) -> Bool
    /// A status shown at the left of the footer while the scope is active (Quick AI's model); clicking runs it.
    func footerStatus(context: ScopeActionContext) -> LauncherAction?
}

extension ScopeProvider {
    func searchUpdates(_ query: String) -> AsyncStream<[ResultSection]> {
        AsyncStream { continuation in
            let task = Task { @MainActor in
                continuation.yield(await self.search(query))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction] { [] }
    func detail(for item: SearchItem, context: ScopeActionContext) -> AnyView? { nil }
    func detailFields(for item: SearchItem) -> [DetailField] { [] }
    func activate(_ item: SearchItem, context: ScopeActionContext) -> Bool { false }
    func primaryActionTitle(for item: SearchItem) -> String? { nil }
    func footerStatus(context: ScopeActionContext) -> LauncherAction? { nil }
    var gridColumns: Int? { nil }
    var numberedShortcuts: Bool { false }
    var detailFillsPanel: Bool { false }
    func submit(_ query: String, context: ScopeActionContext) -> Bool { false }
}

/// One value in a detail pane (a contact's phone number or email) that the keyboard can focus and copy.
struct DetailField: Identifiable {
    let id: String
    /// What the value is, for “Copy …” (“Phone Number”).
    let kind: String
    /// Caption above the value (“mobile”).
    let label: String
    let value: String
    let symbol: String
    /// Opened by clicking the row or ⌘↵.
    var link: String?
    /// Title of the action that opens `link` (“Call”).
    var openTitle = "Open"
}

extension EnvironmentValues {
    /// Index of the keyboard-focused `DetailField` in the detail pane, or `nil` while the result list has focus.
    @Entry var detailFocusIndex: Int?
}

/// Launcher operations available to provider actions.
struct ScopeActionContext {
    /// Opens a URL and closes the launcher.
    let open: @MainActor (String) -> Void
    /// Copies text and closes the launcher.
    let copy: @MainActor (String) -> Void
    /// Clears the query and closes the launcher.
    let close: @MainActor () -> Void
    /// Searches again with the current query, keeping the selection when possible.
    let refresh: @MainActor () -> Void
    /// Replaces the query without leaving the scope.
    let setQuery: @MainActor (String) -> Void
}

extension ScopeActionContext {
    /// Puts `text` on the clipboard, closes the launcher, and pastes it into the front app when
    /// Accessibility is granted (otherwise confirms the copy with a HUD).
    @MainActor
    func paste(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        close()
        if PasteSimulator.canPostEvents {
            PasteSimulator.pasteToFrontApp()
        } else {
            HUD.show("Copied")
        }
    }

    /// Copies `text`, closes the launcher and confirms with a HUD.
    @MainActor
    func copyWithHUD(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        close()
        HUD.show("Copied")
    }

    /// Title for a paste-style primary action.
    @MainActor
    static var pasteTitle: String {
        guard PasteSimulator.canPostEvents else { return "Copy to Clipboard" }
        return NSWorkspace.shared.frontmostApplication?.localizedName.map { "Paste to \($0)" } ?? "Paste"
    }
}
