import Foundation

/// What Finder is showing: the selected items and the front window's folder.
public struct FinderContext: Equatable, Sendable {
    public var selection: [String]
    public var folder: String

    public init(selection: [String], folder: String) {
        self.selection = selection
        self.folder = folder
    }

    /// Parses the output of `FinderContext.script`: the folder on the first line, then one selected path per line.
    public init?(scriptOutput: String) {
        let lines = scriptOutput
            .split(whereSeparator: \.isNewline)
            .map { Self.normalize(String($0)) }
            .filter { !$0.isEmpty }
        guard let folder = lines.first else { return nil }
        self.init(selection: Array(lines.dropFirst()), folder: folder)
    }

    /// Folder to act in: a single selected folder, else the front window's folder.
    public func workingFolder(isDirectory: (String) -> Bool) -> String {
        if selection.count == 1, let only = selection.first, isDirectory(only) {
            return only
        }
        return folder
    }

    /// Paths to copy: the selection, or the folder when nothing is selected.
    public var copyablePaths: [String] {
        selection.isEmpty ? [folder] : selection
    }

    /// First unused "untitled.txt", "untitled 2.txt", … in `folder`.
    public static func untitledFileName(in existing: Set<String>, base: String = "untitled", extension ext: String = "txt") -> String {
        var name = "\(base).\(ext)"
        var index = 2
        while existing.contains(name) {
            name = "\(base) \(index).\(ext)"
            index += 1
        }
        return name
    }

    /// Strips the trailing slash AppleScript puts on folder paths (except for "/").
    static func normalize(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        guard trimmed.count > 1, trimmed.hasSuffix("/") else { return trimmed }
        return String(trimmed.dropLast())
    }

    /// AppleScript that prints the front Finder window's folder (Desktop if none) followed by the selection.
    public static let script = """
        tell application "Finder"
            if (count of Finder windows) > 0 then
                set theFolder to POSIX path of (target of front Finder window as alias)
            else
                set theFolder to POSIX path of (desktop as alias)
            end if
            set out to theFolder & linefeed
            repeat with anItem in (selection as alias list)
                set out to out & POSIX path of anItem & linefeed
            end repeat
            return out
        end tell
        """
}
