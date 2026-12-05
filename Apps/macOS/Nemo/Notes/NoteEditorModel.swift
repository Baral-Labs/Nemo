import AppKit
import OSLog
import NemoCore

/// The state behind the floating note window: one open note (or a new, not yet saved one), autosaved a moment after you stop typing.
/// A note is only created once it has text, and a note emptied out is deleted when the window closes, so blank notes never pile up.
@MainActor @Observable
final class NoteEditorModel {
    enum SaveState { case saved, pending, failed }

    var text = "" {
        didSet {
            guard text != oldValue, !isLoading else { return }
            isDirty = true
            saveState = .pending
            scheduleSave()
        }
    }
    var isPreview = false
    private(set) var saveState = SaveState.saved
    private(set) var noteID: UUID?
    private(set) var isDirty = false

    var title: String { Note.title(of: text) }
    var characterCount: Int { text.count }

    @ObservationIgnored private var isLoading = false
    /// The stored text the editor's text is based on, so a save can keep what was appended meanwhile.
    @ObservationIgnored private var base = ""
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var observer: NSObjectProtocol?
    @ObservationIgnored private let store: NoteStore?
    @ObservationIgnored private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Notes")
    static let autosaveDelay: Duration = .milliseconds(600)

    init(store: NoteStore? = NotesStorage.store) {
        self.store = store
        observer = NotificationCenter.default.addObserver(forName: .notesDidChange, object: nil, queue: .main) { [weak self] note in
            // Changes made by this model's own saves don't come back as reloads.
            let senderID = note.userInfo?["sender"] as? ObjectIdentifier
            MainActor.assumeIsolated {
                guard let self, senderID != ObjectIdentifier(self) else { return }
                self.externalChange()
            }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: Opening

    /// Shows an existing note, or a new one holding `initialText`. Saves what was open first.
    func open(noteID id: UUID?, initialText: String = "") {
        flush()
        var body = initialText
        var openedID: UUID?
        if let id {
            if let note = try? store?.note(id: id) {
                body = note.body
                openedID = id
            }
        }
        load(body: body, id: openedID)
        isPreview = false
    }

    private func load(body: String, id: UUID?) {
        saveTask?.cancel()
        isLoading = true
        noteID = id
        text = body
        base = id == nil ? "" : body
        isLoading = false
        isDirty = false
        saveState = .saved
        // New text (e.g. from "Create note") counts as unsaved.
        if id == nil, !body.isEmpty { isDirty = true; saveState = .pending; scheduleSave() }
    }

    private func externalChange() {
        guard !isDirty, let id = noteID else { return }
        if let note = try? store?.note(id: id) {
            if note.body != text { load(body: note.body, id: id) }
        } else {
            load(body: "", id: nil)
        }
    }

    // MARK: Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.autosaveDelay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes unsaved text now (on a pause in typing, before another note opens, and when the window closes).
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard isDirty, let store else { return }
        do {
            if let id = noteID {
                if let saved = try store.update(id: id, body: text, basedOn: base) {
                    base = saved.body
                    // Text appended elsewhere was merged in; show it.
                    if saved.body != text {
                        isLoading = true
                        text = saved.body
                        isLoading = false
                    }
                } else {
                    // Deleted elsewhere while open: keep what was typed as a new note.
                    noteID = text.isBlank ? nil : try store.create(body: text).id
                    base = noteID == nil ? "" : text
                }
            } else if !text.isBlank {
                noteID = try store.create(body: text).id
                base = text
            }
            isDirty = false
            saveState = .saved
            NotesStorage.notifyChanged(from: self)
        } catch {
            saveState = .failed
            logger.error("Saving note failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Saves, and removes the note if it ended up empty.
    func close() {
        flush()
        if let id = noteID, text.isBlank, (try? store?.delete(id: id)) == true {
            NotesStorage.notifyChanged(from: self)
        }
        load(body: "", id: nil)
    }

    /// Deletes the open note. Returns whether the window should close.
    func deleteNote() {
        saveTask?.cancel()
        if let id = noteID {
            _ = try? store?.delete(id: id)
            NotesStorage.notifyChanged(from: self)
        }
        load(body: "", id: nil)
    }

    var hasContent: Bool { noteID != nil || !text.isBlank }
}

extension String {
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}
