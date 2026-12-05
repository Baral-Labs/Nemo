import Foundation

/// Helpers shared by the scripts Nemo sends to other apps over Apple Events.
public enum AppleScriptString {
    /// A safe AppleScript expression for `text`: quotes and backslashes are escaped and line breaks become
    /// `linefeed` terms, so arbitrary user or model text can't break out of the literal.
    public static func literal(_ text: String) -> String {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\0", with: "")
        let lines = normalized.components(separatedBy: "\n").map { line -> String in
            let escaped = line
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }
        return lines.count == 1 ? lines[0] : "(" + lines.joined(separator: " & linefeed & ") + ")"
    }
}

/// Turns `osascript` failures into messages that are safe and useful to show.
public enum AppleScriptFailure {
    public static func message(for stderr: String, app: String) -> String {
        if stderr.contains("-1743") {
            return "Nemo isn't allowed to control \(app). Allow it in System Settings › Privacy & Security › Automation."
        }
        if stderr.contains("-1712") || stderr.localizedCaseInsensitiveContains("timed out") {
            return "\(app) didn't respond in time."
        }
        if stderr.localizedCaseInsensitiveContains("JavaScript"), stderr.localizedCaseInsensitiveContains("Apple Events") {
            return "\(app) blocks scripts from reading pages. Turn on “Allow JavaScript from Apple Events” "
                + "(Safari: Settings › Developer; Chromium browsers: View › Developer)."
        }
        let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.replacingOccurrences(of: "execution error: ", with: "")
        return cleaned.isEmpty ? "\(app) couldn't complete the request." : String(cleaned.prefix(300))
    }
}

/// Fields and records in script output are separated by control characters that don't occur in text.
public enum AppleScriptRecords {
    public static let fieldSeparator = "\u{1F}"
    public static let recordSeparator = "\u{1E}"

    /// AppleScript that defines `fs` and `rs` for building output.
    static let prelude = """
    set fs to character id 31
    set rs to character id 30
    set out to {}
    """

    /// Joins `out` into one string.
    static let epilogue = """
    set AppleScript's text item delimiters to rs
    return out as text
    """

    public static func parse(_ output: String) -> [[String]] {
        let trimmed = output.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return [] }
        return trimmed.components(separatedBy: recordSeparator).map { $0.components(separatedBy: fieldSeparator) }
    }
}
