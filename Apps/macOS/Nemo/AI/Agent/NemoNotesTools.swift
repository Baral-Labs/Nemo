import Foundation
import NemoAI
import NemoAgent
import NemoCore

// Tools for Nemo Notes, the app's own notes. They're separate from the Apple Notes tools in NotesTools.swift.
// Notes can hold text the agent copied from web pages or mail, so reading them is marked untrusted like Apple Notes; results are capped in size.

private let maxNemoNoteLength = 20_000

private func notesStore() throws -> NoteStore {
    guard Preferences.notesEnabled else { throw ToolError("Nemo Notes is turned off in Settings › Notes.") }
    guard let store = NotesStorage.store else { throw ToolError("Nemo Notes couldn't be opened.") }
    return store
}

private func noteID(_ raw: String) throws -> UUID {
    guard let id = UUID(uuidString: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
        throw ToolError("“\(raw)” isn't a note id. Use an id from nemo_notes_read.")
    }
    return id
}

private func stored<T>(_ work: () throws -> T) throws -> T {
    do { return try work() } catch let error as NoteStoreError {
        throw ToolError(error.errorDescription ?? "The note couldn't be saved.")
    }
}

struct NemoNotesReadTool: AgentTool {
    let name = "nemo_notes_read"
    let title = "Nemo Notes"
    let description = "Searches the user's Nemo Notes (Nemo's own quick Markdown notes, not Apple Notes) by text, best match first, or lists the most recently edited notes when no query is given; pass id instead to read one note's full Markdown. Search returns each note's id, title, edit date and a snippet. Long notes are truncated."
    let risk = ToolRisk.read
    let untrustedOutput = true
    var parameters: JSONValue {
        toolSchema([
            "query": stringProperty("Words to look for. Omit to list recent notes."),
            "id": stringProperty("A note id from an earlier search. Pass it to read that note instead of searching."),
            "limit": numberProperty("Maximum notes to return when searching, 1–50. Default 20."),
        ])
    }

    func run(_ arguments: JSONValue) async throws -> String {
        let store = try notesStore()
        if let raw = arguments.optionalString("id") {
            guard let note = try store.note(id: try noteID(raw)) else { throw ToolError("There is no note with that id.") }
            return "# \(note.title)\nEdited: \(note.updatedAt.formatted(.iso8601))\n\n" + capped(note.body, to: maxNemoNoteLength)
        }
        let limit = arguments.clampedInt("limit", default: 20, in: 1...50)
        let query = arguments.optionalString("query") ?? ""
        let hits: [(note: Note, snippet: String)]
        if query.isEmpty {
            hits = try store.recent(limit: limit).map { ($0, $0.preview) }
        } else {
            hits = try store.search(query, limit: limit).map { ($0.note, $0.snippet) }
        }
        guard !hits.isEmpty else { return query.isEmpty ? "There are no notes yet." : "No notes found." }
        return capped(hits.map { hit in
            var line = "- \(hit.note.title) [id: \(hit.note.id.uuidString)] — edited \(hit.note.updatedAt.formatted(.iso8601))"
            if !hit.snippet.isEmpty, hit.snippet != hit.note.title { line += "\n  \(excerpt(hit.snippet, limit: 160))" }
            return line
        }.joined(separator: "\n"), to: maxNemoNoteLength)
    }
}

struct NemoNotesWriteTool: AgentTool {
    let name = "nemo_notes_write"
    let title = "Write to Nemo Notes"
    let description = "Creates a new Nemo Note (Nemo's own Markdown notes, not Apple Notes) whose first line becomes its title, or, when id is given, adds the text to the end of that existing note without removing anything. Find ids with nemo_notes_read."
    let risk = ToolRisk.write
    var parameters: JSONValue {
        toolSchema([
            "text": stringProperty("The Markdown text. For a new note, start with a title line."),
            "id": stringProperty("A note id from nemo_notes_read. Pass it to add to that note instead of creating one."),
        ], required: ["text"])
    }

    func summary(for arguments: JSONValue) -> String {
        let text = excerpt(arguments.optionalString("text") ?? "")
        guard let id = arguments.optionalString("id") else { return "Create a Nemo note\n\n" + text }
        return "Add to Nemo note \(id)\n\n" + text
    }

    func run(_ arguments: JSONValue) async throws -> String {
        let store = try notesStore()
        let text = try arguments.requiredString("text")
        guard !text.allSatisfy(\.isWhitespace) else { throw ToolError("The note is empty.") }
        guard let raw = arguments.optionalString("id") else {
            let note = try stored { try store.create(body: text) }
            NotesStorage.notifyChanged()
            return "Created the note “\(note.title)” [id: \(note.id.uuidString)]."
        }
        guard let note = try stored({ try store.append(id: try noteID(raw), text: text) }) else {
            throw ToolError("There is no note with that id.")
        }
        NotesStorage.notifyChanged()
        return "Added the text to the note “\(note.title)”."
    }
}
