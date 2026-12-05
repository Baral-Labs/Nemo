import Foundation
import OSLog
import NemoCore

extension Notification.Name {
    /// Posted (on the main thread) after a note is created, edited or deleted by anything but the open editor itself.
    static let notesDidChange = Notification.Name("NemoNotesDidChange")
}

/// The one shared notes database. `NoteStore` is thread-safe, so the launcher, the note window and agent tools use it directly.
enum NotesStorage {
    static let store: NoteStore? = {
        do {
            return try NoteStore(directory: AppPaths.notesDirectory)
        } catch {
            Logger(subsystem: AppIdentity.bundleIdentifier, category: "Notes")
                .error("Opening notes failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }()

    /// Tells open windows and lists that notes changed.
    static func notifyChanged(from sender: AnyObject? = nil) {
        let senderID = sender.map(ObjectIdentifier.init)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .notesDidChange, object: nil, userInfo: senderID.map { ["sender": $0] })
        }
    }
}
