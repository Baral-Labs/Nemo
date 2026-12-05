import Foundation

/// What the user is looking at in the frontmost app, for context-aware commands.
public enum FrontContext: Equatable, Sendable {
    /// The active tab of a browser.
    case browser(url: String, title: String)
    /// Finder's front window and selection.
    case finder(FinderContext)
    /// The file open in another app's focused window.
    case document(path: String)

    /// Text for "Copy Current Link or Path".
    public var copyText: String {
        switch self {
        case .browser(let url, _): url
        case .finder(let finder): finder.copyablePaths.joined(separator: "\n")
        case .document(let path): path
        }
    }

    /// Markdown link(s): `[title](url)` for tabs, `[name](file:///…)` for files.
    public var markdownLink: String {
        switch self {
        case .browser(let url, let title):
            Self.markdown(title: title.isEmpty ? url : title, url: url)
        case .finder(let finder):
            finder.copyablePaths.map(Self.fileMarkdown).joined(separator: "\n")
        case .document(let path):
            Self.fileMarkdown(path)
        }
    }

    /// Folder to run "Open Terminal Here" and friends in, or `nil` when the context has none (a browser tab).
    public func workingFolder(isDirectory: (String) -> Bool) -> String? {
        switch self {
        case .browser: nil
        case .finder(let finder): finder.workingFolder(isDirectory: isDirectory)
        case .document(let path): isDirectory(path) ? path : (path as NSString).deletingLastPathComponent
        }
    }

    /// Short description for the HUD.
    public var summary: String {
        switch self {
        case .browser(let url, _): url
        case .finder(let finder):
            finder.copyablePaths.count == 1
                ? (finder.copyablePaths[0] as NSString).abbreviatingWithTildeInPath
                : "\(finder.copyablePaths.count) paths"
        case .document(let path): (path as NSString).abbreviatingWithTildeInPath
        }
    }

    /// Converts an `AXDocument` value (usually a `file://` URL string) to a POSIX path.
    public static func documentPath(fromAXDocument value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/") { return trimmed }
        guard let url = URL(string: trimmed), url.isFileURL else { return nil }
        let path = url.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    static func markdown(title: String, url: String) -> String {
        let escaped = title
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        let target = url.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: ")", with: "%29")
        return "[\(escaped)](\(target))"
    }

    static func fileMarkdown(_ path: String) -> String {
        markdown(title: (path as NSString).lastPathComponent, url: URL(filePath: path).absoluteString)
    }
}
