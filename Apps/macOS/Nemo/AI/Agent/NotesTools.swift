import Foundation
import NemoAI
import NemoAgent
import NemoCore

private let notesApp = "Notes"
private let maxNoteLength = 20_000

struct AppleNotesReadTool: AgentTool {
    let name = "apple_notes_read"
    let title = "Apple Notes"
    let description = "Searches the user's Apple Notes by title and text, newest first, or lists recent notes when no query is given; pass id instead to read one note's full text. Search returns each note's id, title, folder and modified date. Long notes are truncated."
    let risk = ToolRisk.read
    let untrustedOutput = true
    var parameters: JSONValue {
        toolSchema([
            "query": stringProperty("Text to look for in notes. Omit to list recent notes."),
            "id": stringProperty("A note id from an earlier search. Pass it to read that note instead of searching."),
            "folder": stringProperty("Only notes in this folder (name)."),
            "limit": numberProperty("Maximum notes to return when searching, 1–50. Default 20."),
        ])
    }

    func run(_ arguments: JSONValue) async throws -> String {
        if let id = arguments.optionalString("id") { return try await read(id) }
        return try await search(arguments)
    }

    private func search(_ arguments: JSONValue) async throws -> String {
        let query = arguments.optionalString("query")
        let script = NotesScript.searchScript(
            query: query,
            folder: arguments.optionalString("folder"),
            limit: arguments.clampedInt("limit", default: 20, in: 1...50)
        )
        let notes = NotesScript.parseSummaries(try await runScript(script, app: notesApp, timeout: 30))
        guard !notes.isEmpty else { return "No notes found." }
        return notes.map { note in
            var line = "- \(note.title.isEmpty ? "Untitled" : note.title) [id: \(note.id)]"
            if !note.folder.isEmpty { line += " — \(note.folder)" }
            if !note.modified.isEmpty { line += " — modified \(note.modified)" }
            return line
        }.joined(separator: "\n")
    }

    private func read(_ id: String) async throws -> String {
        guard NotesScript.isValidID(id) else { throw ToolError("“\(id)” isn't a note id. Search apple_notes_read first and use an id from the results.") }
        let output = try await runScript(NotesScript.readScript(id: id), app: notesApp, timeout: 15)
        guard let note = NotesScript.parseNote(output) else { throw ToolError("Couldn't read that note.") }
        var header = "# \(note.summary.title)"
        if !note.summary.folder.isEmpty { header += "\nFolder: \(note.summary.folder)" }
        if !note.summary.modified.isEmpty { header += "\nModified: \(note.summary.modified)" }
        return header + "\n\n" + capped(note.text, to: maxNoteLength)
    }
}

struct AppleNotesWriteTool: AgentTool {
    let name = "apple_notes_write"
    let title = "Write to Apple Notes"
    let description = "Creates a new Apple Note from title and text, or, when id is given, adds the text to the end of that existing note without removing anything. Find ids with apple_notes_read."
    let risk = ToolRisk.write
    var parameters: JSONValue {
        toolSchema([
            "text": stringProperty("The note's text. Line breaks become paragraphs."),
            "title": stringProperty("The new note's title. Required unless id is given."),
            "id": stringProperty("A note id from apple_notes_read. Pass it to add to that note instead of creating one."),
            "folder": stringProperty("The folder to create the note in (name). Omit for the default folder."),
        ], required: ["text"])
    }

    func summary(for arguments: JSONValue) -> String {
        let text = excerpt(arguments.optionalString("text") ?? "")
        if let id = arguments.optionalString("id") { return "Add to note \(id)\n\n" + text }
        var line = "Create note “\(arguments.optionalString("title") ?? "?")”"
        if let folder = arguments.optionalString("folder") { line += " in \(folder)" }
        return line + "\n\n" + text
    }

    func run(_ arguments: JSONValue) async throws -> String {
        let text = try arguments.requiredString("text")
        if let id = arguments.optionalString("id") { return try await append(text, to: id) }
        let title = try arguments.requiredString("title")
        let script = NotesScript.createScript(title: title, body: text, folder: arguments.optionalString("folder"))
        let id = try await runScript(script, app: notesApp, timeout: 20).trimmingCharacters(in: .whitespacesAndNewlines)
        return "Created the note “\(title)” [id: \(id)]."
    }

    private func append(_ text: String, to id: String) async throws -> String {
        guard NotesScript.isValidID(id) else { throw ToolError("“\(id)” isn't a note id. Use an id from apple_notes_read.") }
        let title = try await runScript(NotesScript.appendScript(id: id, text: text), app: notesApp, timeout: 20)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "Added the text to the note “\(title)”."
    }
}
