import AppKit
import NemoCore
import SwiftUI

/// A panel that closes on ⌘W even though the app has no File menu.
private final class NotePanel: NSPanel {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override var canBecomeKey: Bool { true }
}

/// The note window: one panel that floats above other apps and is reused for whichever note is open.
@MainActor
final class NoteWindowController: NSObject, NSWindowDelegate {
    static let shared = NoteWindowController()

    private let model = NoteEditorModel()
    private var window: NSPanel?

    /// Opens the note `id`, or a new note holding `text`.
    func show(noteID: UUID? = nil, newText: String = "") {
        model.open(noteID: noteID, initialText: newText)
        present()
    }

    private func newNote() {
        model.open(noteID: nil)
    }

    private func present() {
        if window == nil {
            let view = NoteWindowView(
                model: model,
                onNew: { [weak self] in self?.newNote() },
                onDelete: { [weak self] in
                    self?.model.deleteNote()
                    self?.window?.performClose(nil)
                }
            )
            let hosting = NSHostingController(rootView: view)
            hosting.sizingOptions = []
            let panel = NotePanel(contentViewController: hosting)
            panel.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            panel.title = "Note"
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = false
            panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.setContentSize(NSSize(width: 460, height: 400))
            panel.contentMinSize = NSSize(width: 320, height: 240)
            panel.setFrameAutosaveName("NemoNote")
            if !panel.setFrameUsingName("NemoNote") { panel.center() }
            window = panel
        }
        if let window { AppPresence.shared.present(window) }
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        model.close()
    }
}
