import Foundation

public struct NoteSummary: Sendable, Equatable {
    public let id: String
    public let title: String
    public let folder: String
    public let modified: String
}

public struct NoteContent: Sendable, Equatable {
    public let summary: NoteSummary
    public let text: String
}

/// AppleScript for Apple Notes.
public enum NotesScript {
    static let bundleIdentifier = "com.apple.Notes"
    static let trashFolderName = "Recently Deleted"

    /// Notes ids look like `x-coredata://…/ICNote/p123`.
    public static func isValidID(_ id: String) -> Bool {
        id.hasPrefix("x-coredata://") && !id.contains("\n") && id.count < 300
    }

    /// One record per note: id, title, folder, modified date. Matches against the note's text, which starts with its title.
    public static func searchScript(query: String?, folder: String?, limit: Int) -> String {
        let scope = folder == nil ? "every note" : "every note of f"
        let filter = query.map { " whose plaintext contains \(AppleScriptString.literal($0))" } ?? ""
        let cap = max(limit, 1)
        // Deleted notes stay in "Recently Deleted" for 30 days and would otherwise show up in unscoped searches. Notes also returns some matches twice, so ids are deduplicated.
        let keep = folder == nil ? "folderName is not \"\(trashFolderName)\"" : "true"
        return """
        \(AppleScriptRecords.prelude)
        tell application id "\(bundleIdentifier)"
            \(folderLookup(folder))
            set found to \(scope)\(filter)
            set kept to 0
            set seen to {}
            repeat with i from 1 to count of found
                set n to item i of found
                set nid to id of n
                set folderName to ""
                try
                    set c to container of n
                    set folderName to name of c
                end try
                if \(keep) and seen does not contain nid then
                    set end of seen to nid
                    set d to ""
                    try
                        set d to (modification date of n) as «class isot» as string
                    end try
                    set end of out to nid & fs & (name of n) & fs & folderName & fs & d
                    set kept to kept + 1
                    if kept >= \(cap) then exit repeat
                end if
            end repeat
        end tell
        \(AppleScriptRecords.epilogue)
        """
    }

    public static func parseSummaries(_ output: String) -> [NoteSummary] {
        AppleScriptRecords.parse(output).compactMap { fields in
            guard fields.count >= 4, isValidID(fields[0]) else { return nil }
            return NoteSummary(id: fields[0], title: fields[1], folder: fields[2], modified: fields[3])
        }
    }

    /// Id, title, folder, modified date, then the note's plain text.
    public static func readScript(id: String) -> String {
        """
        set fs to character id 31
        tell application id "\(bundleIdentifier)"
            set n to note id \(AppleScriptString.literal(id))
            set folderName to ""
            try
                set c to container of n
                set folderName to name of c
            end try
            set d to ""
            try
                set d to (modification date of n) as «class isot» as string
            end try
            return (id of n) & fs & (name of n) & fs & folderName & fs & d & fs & (plaintext of n)
        end tell
        """
    }

    public static func parseNote(_ output: String) -> NoteContent? {
        let fields = output.trimmingCharacters(in: .newlines).components(separatedBy: AppleScriptRecords.fieldSeparator)
        guard fields.count >= 5, isValidID(fields[0]) else { return nil }
        let summary = NoteSummary(id: fields[0], title: fields[1], folder: fields[2], modified: fields[3])
        return NoteContent(summary: summary, text: fields[4...].joined(separator: AppleScriptRecords.fieldSeparator))
    }

    /// Creates a note whose first line is `title`; returns the new note's id.
    public static func createScript(title: String, body: String, folder: String?) -> String {
        let destination = folder == nil ? "" : " at f"
        return """
        tell application id "\(bundleIdentifier)"
            \(folderLookup(folder))
            set n to make new note\(destination) with properties {body:\(AppleScriptString.literal(html(title: title, body: body)))}
            return id of n
        end tell
        """
    }

    /// Adds `text` to the end of a note; returns the note's title.
    public static func appendScript(id: String, text: String) -> String {
        """
        tell application id "\(bundleIdentifier)"
            set n to note id \(AppleScriptString.literal(id))
            set body of n to (body of n) & \(AppleScriptString.literal(html(title: nil, body: text)))
            return name of n
        end tell
        """
    }

    /// Notes stores HTML: the title becomes the first line, each paragraph a block.
    public static func html(title: String?, body: String) -> String {
        var blocks: [String] = []
        if let title, !title.isEmpty { blocks.append("<div><h1>\(escape(title))</h1></div>") }
        let lines = body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for line in lines {
            blocks.append(line.isEmpty ? "<div><br></div>" : "<div>\(escape(line))</div>")
        }
        return blocks.joined()
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func folderLookup(_ folder: String?) -> String {
        guard let folder else { return "" }
        let name = AppleScriptString.literal(folder)
        return """
        set f to missing value
        try
            set f to first folder whose name is \(name)
        end try
        if f is missing value then error "No Notes folder named " & \(name) & "."
        """
    }
}
