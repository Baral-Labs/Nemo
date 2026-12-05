import AppKit
import OSLog
import SwiftUI
import NemoCore

/// Nemo Notes scope (`nn`): recent notes, full-text search as you type, and a Create row for new text.
/// ↵ opens the note in the floating note window.
@MainActor
final class NotesScopeProvider: ScopeProvider {
    let scope = SearchScope.notes

    private var notes: [UUID: Note] = [:]
    private static let disabledKey = "notes.disabled"
    private static let createKey = "notes.create"
    private static let displayLimit = 100
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Notes")

    func search(_ query: String) async -> [ResultSection] {
        guard Preferences.notesEnabled else {
            return [ResultSection("Nemo Notes", items: [SearchItem(
                stableKey: Self.disabledKey,
                title: "Nemo Notes is off",
                subtitle: "Turn it on in Settings › Notes",
                subtype: .systemCommand,
                target: .command(id: Self.disabledKey),
                symbolName: "pause.circle"
            )])]
        }
        guard let store = NotesStorage.store else {
            return [ResultSection("Nemo Notes", items: [SearchItem(
                stableKey: "notes.unavailable",
                title: "Notes couldn't be opened",
                subtitle: "Check the log for details",
                subtype: .systemCommand,
                target: .command(id: "notes.unavailable"),
                symbolName: "exclamationmark.triangle"
            )])]
        }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        createText = text
        let now = Date.now
        var found: [Note] = []
        var items: [SearchItem] = []
        do {
            if text.isEmpty {
                found = try store.recent(limit: Self.displayLimit)
                items = found.map { Self.item(for: $0, subtitle: $0.preview, now: now) }
            } else {
                let hits = try store.search(text, limit: Self.displayLimit)
                found = hits.map(\.note)
                items = hits.map { Self.item(for: $0.note, subtitle: $0.snippet, now: now) }
            }
        } catch {
            logger.error("Searching notes failed: \(String(describing: error), privacy: .public)")
        }
        notes = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let create = SearchItem(
            stableKey: Self.createKey,
            title: text.isEmpty ? "New Note" : "Create note",
            subtitle: text.isEmpty ? "Start writing" : String(text.prefix(120)),
            subtype: .systemCommand,
            target: .command(id: Self.createKey),
            symbolName: "square.and.pencil"
        )
        if text.isEmpty {
            return [ResultSection("", items: [create]), ResultSection("Recent", items: items)]
        }
        return [ResultSection("Notes", items: items), ResultSection("", items: [create])]
    }

    func primaryActionTitle(for item: SearchItem) -> String? {
        switch item.stableKey {
        case Self.disabledKey: "Open Settings"
        case Self.createKey: "Create Note"
        default: note(for: item) == nil ? nil : "Open Note"
        }
    }

    func activate(_ item: SearchItem, context: ScopeActionContext) -> Bool {
        switch item.stableKey {
        case Self.disabledKey:
            context.close()
            (NSApp.delegate as? AppDelegate)?.showSettings(pane: SettingsPane.notes.rawValue)
            return true
        case Self.createKey:
            context.close()
            NoteWindowController.shared.show(newText: createText)
            return true
        default:
            guard let note = note(for: item) else { return false }
            context.close()
            NoteWindowController.shared.show(noteID: note.id)
            return true
        }
    }

    /// The full text typed after `nn` (the Create row's subtitle is cut for display).
    private var createText = ""

    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction] {
        guard let note = note(for: item) else { return [] }
        return [
            LauncherAction(id: "openNote", title: "Open", symbol: "square.and.pencil") {
                context.close()
                NoteWindowController.shared.show(noteID: note.id)
            },
            LauncherAction(id: "copyNote", title: "Copy as Markdown", symbol: "doc.on.doc", shortcut: "⌘↵") {
                context.copyWithHUD(note.body)
            },
            LauncherAction(id: "deleteNote", title: "Delete…", symbol: "trash", shortcut: "⌃X") { [weak self] in
                self?.confirmDelete(note, context: context)
            },
        ]
    }

    func detail(for item: SearchItem, context: ScopeActionContext) -> AnyView? {
        guard let note = note(for: item) else { return nil }
        return AnyView(NoteDetailView(note: note))
    }

    private func confirmDelete(_ note: Note, context: ScopeActionContext) {
        let alert = NSAlert()
        alert.messageText = "Delete “\(note.title)”?"
        alert.informativeText = "This can't be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        _ = try? NotesStorage.store?.delete(id: note.id)
        NotesStorage.notifyChanged()
        context.refresh()
    }

    private func note(for item: SearchItem) -> Note? {
        Note.id(fromKey: item.stableKey).flatMap { notes[$0] }
    }

    private static func item(for note: Note, subtitle: String, now: Date) -> SearchItem {
        SearchItem(
            stableKey: note.stableKey,
            title: note.title,
            subtitle: subtitle.isEmpty ? nil : subtitle,
            subtype: .systemCommand,
            target: .command(id: note.stableKey),
            symbolName: "note.text",
            accessory: RelativeTime.short(note.updatedAt, now: now)
        )
    }
}

private struct NoteDetailView: View {
    let note: Note

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                MarkdownView(text: note.body)
                    .padding(12)
            }
            Divider()
            HStack {
                Text("Edited \(note.updatedAt.formatted(.relative(presentation: .named)))")
                Spacer()
                Text("\(note.body.count) characters")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }
}
