import Foundation
import NemoAgent
import NemoAI
import NemoCore

private func displayPath(_ path: String) -> String {
    let home = NSHomeDirectory()
    return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}

private func expandedPath(_ path: String) -> String {
    (path as NSString).expandingTildeInPath
}

struct SearchFilesTool: AgentTool {
    let name = "search_files"
    let title = "Search Files"
    let description = "Finds files and folders on this Mac with Spotlight. Matches file names by default; set contents to true to search inside documents."
    let risk = ToolRisk.read
    let untrustedOutput = true
    var parameters: JSONValue {
        toolSchema([
            "query": stringProperty("Words to match in the file name (or contents)."),
            "contents": boolProperty("Search document text instead of names. Default false."),
            "limit": numberProperty("Maximum results, 1–50. Default 20."),
        ], required: ["query"])
    }

    func run(_ arguments: JSONValue) async throws -> String {
        let query = try arguments.requiredString("query")
        let limit = arguments.clampedInt("limit", default: 20, in: 1...50)
        let excluded = Preferences.excludedFolders
        let results: [FileCandidate]
        if arguments["contents"]?.bool == true {
            guard let text = FileSearch.contentQueryString(query), let predicate = NSPredicate(fromMetadataQueryString: text) else {
                throw ToolError("Content searches need at least \(FileSearch.minimumContentQueryLength) characters.")
            }
            let candidates = await SpotlightQuery.run(predicate: predicate, scopes: [NSMetadataQueryUserHomeScope], limit: 300)
            results = FileSearch.contentResults(candidates, excludingPaths: [], excluded: excluded, limit: limit)
        } else {
            let subpredicates = FileSearch.terms(query).map {
                NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, FileSearch.likePattern($0))
            }
            guard !subpredicates.isEmpty else { throw ToolError("“query” is empty.") }
            let predicate = subpredicates.count == 1 ? subpredicates[0] : NSCompoundPredicate(andPredicateWithSubpredicates: subpredicates)
            let candidates = await SpotlightQuery.run(predicate: predicate, scopes: [NSMetadataQueryLocalComputerScope], limit: 600)
            results = FileSearch.rank(candidates, query: query, limit: limit, excluded: excluded)
        }
        guard !results.isEmpty else { return "No files found for “\(query)”." }
        return results.map { file in
            var line = "- \(displayPath(file.path))\(file.isFolder ? "/" : "")"
            if let used = file.lastUsed { line += " · last used \(ToolDate.format(used, includeTime: false))" }
            return line
        }.joined(separator: "\n")
    }
}

struct ReadTextFileTool: AgentTool {
    let name = "read_text_file"
    let title = "Read File"
    let description = "Reads a text file (or lists a folder) on this Mac. Large files are truncated."
    let risk = ToolRisk.read
    let untrustedOutput = true
    static let maxBytes = 40_000
    /// Credentials stay out of model context even though reads don't ask.
    static let blockedFolders = ["~/.ssh", "~/.gnupg", "~/.aws", "~/.config/gh", "~/Library/Keychains", "~/Library/Cookies"]
    var parameters: JSONValue {
        toolSchema(["path": stringProperty("Absolute path or one starting with ~.")], required: ["path"])
    }

    func run(_ arguments: JSONValue) async throws -> String {
        let path = URL(filePath: expandedPath(try arguments.requiredString("path"))).standardizedFileURL.resolvingSymlinksInPath().path
        guard path.hasPrefix("/") else { throw ToolError("Use an absolute path or one starting with ~.") }
        let blocked = FileSearch.normalizeExclusions(Self.blockedFolders, home: NSHomeDirectory())
        if blocked.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            throw ToolError("Nemo doesn't read credential folders.")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw ToolError("No file at \(displayPath(path)).")
        }
        if isDirectory.boolValue {
            let names = try FileManager.default.contentsOfDirectory(atPath: path).filter { !$0.hasPrefix(".") }.sorted()
            let shown = names.prefix(200).map { name -> String in
                var child: ObjCBool = false
                FileManager.default.fileExists(atPath: path + "/" + name, isDirectory: &child)
                return "- \(name)\(child.boolValue ? "/" : "")"
            }
            let more = names.count > 200 ? "\n(\(names.count - 200) more)" : ""
            return names.isEmpty ? "\(displayPath(path)) is empty." : shown.joined(separator: "\n") + more
        }
        guard let handle = FileHandle(forReadingAtPath: path) else { throw ToolError("Can't open \(displayPath(path)).") }
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.maxBytes + 1) ?? Data()
        guard !data.prefix(8000).contains(0) else {
            throw ToolError("\(displayPath(path)) isn't a text file.")
        }
        let truncated = data.count > Self.maxBytes
        let text = String(decoding: data.prefix(Self.maxBytes), as: UTF8.self)
        return truncated ? text + "\n[truncated after \(Self.maxBytes) bytes]" : text
    }
}
