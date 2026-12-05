import Foundation

/// A file found by the platform index (Spotlight on macOS).
public struct FileCandidate: Sendable, Hashable {
    public var path: String
    public var name: String
    public var isFolder: Bool
    public var lastUsed: Date?

    public init(path: String, name: String? = nil, isFolder: Bool = false, lastUsed: Date? = nil) {
        self.path = path
        self.name = name ?? (path as NSString).lastPathComponent
        self.isFolder = isFolder
        self.lastUsed = lastUsed
    }

    public func searchItem(home: String) -> SearchItem {
        SearchItem(
            stableKey: "file:\(path)",
            title: name,
            subtitle: FileSearch.displayPath((path as NSString).deletingLastPathComponent, home: home),
            subtype: isFolder ? .folder : .file,
            source: .file,
            target: .file(path: path)
        )
    }
}

/// Platform-independent parts of file search: query parsing, Spotlight predicate text, filtering and ranking.
public enum FileSearch {
    public static let minimumQueryLength = 2

    /// Whitespace-separated terms; every term must appear in the file name.
    public static func terms(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// A Spotlight `LIKE` pattern matching names that contain `term`, with wildcard characters escaped.
    public static func likePattern(_ term: String) -> String {
        var escaped = ""
        for ch in term {
            if "*?\\".contains(ch) { escaped.append("\\") }
            escaped.append(ch)
        }
        return "*\(escaped)*"
    }

    private static let noiseComponents: Set<String> = ["node_modules", "DerivedData", "Caches", ".build", "Pods", "__pycache__"]

    /// Folders hidden from file results by default: SDKs, toolchains and man pages. Users can edit the list.
    public static let defaultExcludedFolders = [
        "/Library/Developer",
        "/Applications/Xcode.app",
        "/Applications/Xcode-beta.app",
        "/usr/share/man",
        "/usr/local/share/man",
        "/opt/homebrew/share/man",
        "/opt/homebrew/Cellar",
        "~/Library/Developer",
    ]

    /// `excluded` entries with `~` expanded and trailing slashes dropped; blank lines are ignored.
    public static func normalizeExclusions(_ excluded: [String], home: String) -> [String] {
        let home = home.hasSuffix("/") ? String(home.dropLast()) : home
        return excluded.compactMap { raw in
            var path = raw.trimmingCharacters(in: .whitespaces)
            guard !path.isEmpty else { return nil }
            if path == "~" { path = home } else if path.hasPrefix("~/") { path = home + path.dropFirst() }
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            return path
        }
    }

    /// Whether `path` is `folder` or inside it.
    static func isInside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// Man pages anywhere: `…/man/man1/ls.1`, `…/man3/printf.3.gz`.
    static func isManPage(_ components: [Substring]) -> Bool {
        guard components.count >= 2 else { return false }
        let section = components[components.count - 2]
        return section.count >= 4 && section.hasPrefix("man") && section.dropFirst(3).first?.isNumber == true
            || (section == "cat1" || section == "cat3" || section == "cat8")
    }

    /// Paths that are rarely what the user is looking for (caches, dependencies, hidden folders, inside bundles,
    /// man pages, and anything inside `excluded`, which must already be normalized).
    public static func isNoise(_ path: String, excluded: [String] = []) -> Bool {
        if excluded.contains(where: { isInside(path, $0) }) { return true }
        let components = path.split(separator: "/")
        if isManPage(components) { return true }
        for component in components.dropLast() {
            if component.hasPrefix(".") || noiseComponents.contains(String(component)) { return true }
            if let dot = component.lastIndex(of: "."),
               ["app", "bundle", "framework", "photoslibrary", "xcarchive", "xcassets", "lproj"].contains(component[component.index(after: dot)...].lowercased()) {
                return true
            }
        }
        return components.last?.hasPrefix(".") ?? false
    }

    /// `~/Documents/x` for paths under `home`.
    public static func displayPath(_ path: String, home: String) -> String {
        let home = home.hasSuffix("/") ? String(home.dropLast()) : home
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// Orders candidates whose names contain every term: exact name, then name prefix, then word prefix, then any;
    /// ties go to the most recently used, then the shallowest path.
    public static func rank(_ candidates: [FileCandidate], query: String, limit: Int = 50, excluded: [String] = []) -> [FileCandidate] {
        let terms = terms(query).map { $0.lowercased() }
        guard !terms.isEmpty else { return Array(candidates.prefix(limit)) }
        let phrase = terms.joined(separator: " ")

        var seen = Set<String>()
        let scored: [(FileCandidate, Int)] = candidates.compactMap { candidate in
            guard !isNoise(candidate.path, excluded: excluded), seen.insert(candidate.path).inserted else { return nil }
            let name = candidate.name.lowercased()
            guard terms.allSatisfy(name.contains) else { return nil }
            let stem = (name as NSString).deletingPathExtension
            let tier: Int
            if name == phrase || stem == phrase {
                tier = 0
            } else if name.hasPrefix(phrase) {
                tier = 1
            } else if terms.allSatisfy({ isWordPrefix($0, in: name) }) {
                tier = 2
            } else {
                tier = 3
            }
            return (candidate, tier)
        }
        return scored.sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
            let l = lhs.0.lastUsed ?? .distantPast, r = rhs.0.lastUsed ?? .distantPast
            if l != r { return l > r }
            let ld = lhs.0.path.count(where: { $0 == "/" }), rd = rhs.0.path.count(where: { $0 == "/" })
            if ld != rd { return ld < rd }
            return lhs.0.path < rhs.0.path
        }
        .prefix(limit)
        .map(\.0)
    }

    // MARK: Content search

    public static let minimumContentQueryLength = 3

    /// A Spotlight query string matching documents whose text contains words starting with every term
    /// (case-, diacritic- and word-insensitive, like Spotlight's own content search).
    public static func contentQueryString(_ query: String) -> String? {
        let terms = terms(query)
        guard !terms.isEmpty, query.trimmingCharacters(in: .whitespaces).count >= minimumContentQueryLength else { return nil }
        return terms.map { term in
            var escaped = ""
            for ch in term {
                if "\\\"*?".contains(ch) { escaped.append("\\") }
                escaped.append(ch)
            }
            return "kMDItemTextContent == \"\(escaped)*\"cdw"
        }.joined(separator: " && ")
    }

    /// Content matches not already listed as name matches, without noise, most recently used first (input order).
    public static func contentResults(_ candidates: [FileCandidate], excludingPaths shown: Set<String>, excluded: [String] = [], limit: Int = 20) -> [FileCandidate] {
        var seen = shown
        var results: [FileCandidate] = []
        for candidate in candidates where results.count < limit {
            guard !candidate.isFolder, !isNoise(candidate.path, excluded: excluded), seen.insert(candidate.path).inserted else { continue }
            results.append(candidate)
        }
        return results
    }

    /// Whether `term` starts a word in `name` (at the start or after a non-alphanumeric character).
    static func isWordPrefix(_ term: String, in name: String) -> Bool {
        var searchStart = name.startIndex
        while let range = name.range(of: term, range: searchStart..<name.endIndex) {
            if range.lowerBound == name.startIndex { return true }
            let before = name[name.index(before: range.lowerBound)]
            if !before.isLetter && !before.isNumber { return true }
            searchStart = name.index(after: range.lowerBound)
        }
        return false
    }
}
