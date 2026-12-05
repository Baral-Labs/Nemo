import CryptoKit
import Foundation

/// A Raycast-format script command: an executable file whose header comments declare `@raycast.*` metadata.
public struct ScriptCommand: Sendable, Hashable, Identifiable {
    public enum Mode: String, Sendable, Hashable {
        case fullOutput, compact, silent, inline
    }

    public enum Icon: Sendable, Hashable {
        case emoji(String)
        case file(path: String)
        case remote(String)
    }

    public static let keyPrefix = "script:"

    /// `script-<sha1 prefix of the path>`; stable for a file at a given location.
    public var id: String
    public var title: String
    public var mode: Mode
    public var description: String?
    public var packageName: String
    public var icon: Icon?
    public var scriptPath: String
    public var refreshTime: String?
    public var currentDirectoryPath: String
    public var needsConfirmation: Bool
    public var arguments: [ScriptArgument]
    public var keywords: [String]

    public var scriptDirectory: String { (scriptPath as NSString).deletingLastPathComponent }
    public var slug: String { Self.slug(forPath: scriptPath) }

    /// Parses a script's header; `nil` unless it has `schemaVersion 1`, a title, and a known mode.
    /// - Parameter managedFolder: The app's own scripts folder. Scripts inside it get IDs from their
    ///   path relative to it, so hotkeys and aliases survive the folder moving (as it did with the rename).
    public static func parse(
        source: String, path: String, home: String = NSHomeDirectory(), managedFolder: String? = nil
    ) -> ScriptCommand? {
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let scriptPath = (path as NSString).standardizingPath
        let scriptDir = (scriptPath as NSString).deletingLastPathComponent
        var metadata: [String: String] = [:]
        var arguments: [Int: ScriptArgument] = [:]

        for line in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).prefix(120) {
            guard let (key, value) = metadataPair(String(line)) else { continue }
            if key.hasPrefix("argument"), let index = Int(key.dropFirst("argument".count)), (1...3).contains(index) {
                if let argument = ScriptArgument.parse(value, index: index) { arguments[index] = argument }
            } else {
                metadata[key] = value
            }
        }

        guard metadata["schemaVersion"] == "1",
              let title = metadata["title"], !title.isEmpty,
              let parsedMode = Mode(rawValue: metadata["mode"] ?? "")
        else { return nil }
        let refreshTime = normalizeRefreshTime(metadata["refreshTime"] ?? "")
        let mode: Mode = parsedMode == .inline && refreshTime == nil ? .compact : parsedMode

        let directory = metadata["currentDirectoryPath"].flatMap { $0.isEmpty ? nil : $0 }
            .map { resolve($0, relativeTo: scriptDir, home: home) } ?? scriptDir
        let packageName = metadata["packageName"].flatMap { $0.isEmpty ? nil : $0 } ?? (scriptDir as NSString).lastPathComponent
        let description = metadata["description"].flatMap { $0.isEmpty ? nil : $0 }
        let iconValue = metadata["iconDark"].flatMap { $0.isEmpty ? nil : $0 } ?? metadata["icon"] ?? ""
        guard !slug(forPath: scriptPath).isEmpty else { return nil }

        var keywords: [String] = []
        for part in [title, description ?? "", packageName, (scriptPath as NSString).lastPathComponent] {
            for word in keywordParts(part) where !keywords.contains(word) { keywords.append(word) }
        }
        for word in ["script", "command"] where !keywords.contains(word) { keywords.append(word) }

        return ScriptCommand(
            id: hashID(idPath(scriptPath, managedFolder: managedFolder)),
            title: title,
            mode: mode,
            description: description,
            packageName: packageName,
            icon: resolveIcon(iconValue, scriptDir: scriptDir, home: home),
            scriptPath: scriptPath,
            refreshTime: refreshTime,
            currentDirectoryPath: directory,
            needsConfirmation: parseBool(metadata["needsConfirmation"]),
            arguments: arguments.keys.sorted().compactMap { arguments[$0] },
            keywords: keywords
        )
    }

    public var searchItem: SearchItem {
        SearchItem(
            stableKey: Self.keyPrefix + id,
            title: title,
            subtitle: packageName,
            subtype: .scriptCommand,
            keywords: keywords,
            target: .command(id: Self.keyPrefix + id),
            symbolName: icon == nil ? "terminal" : nil
        )
    }

    /// Executable and arguments: the shebang interpreter (if any) runs the script with the argument values.
    public func invocation(firstLine: String, arguments values: [String]) -> (executable: String, arguments: [String]) {
        let shebang = Self.shebang(firstLine)
        guard let interpreter = shebang.first else { return ("/bin/bash", [scriptPath] + values) }
        return (interpreter, Array(shebang.dropFirst()) + [scriptPath] + values)
    }

    /// Positional values for each declared argument, or the required ones that are empty.
    public func argumentValues(_ input: [String]) -> Result<[String], MissingArguments> {
        var values: [String] = []
        var missing: [ScriptArgument] = []
        for (offset, argument) in arguments.enumerated() {
            let raw = offset < input.count ? input[offset] : ""
            if raw.trimmingCharacters(in: .whitespaces).isEmpty {
                if argument.isRequired { missing.append(argument) }
                values.append("")
            } else {
                values.append(argument.percentEncoded ? Self.percentEncode(raw) : raw)
            }
        }
        return missing.isEmpty ? .success(values) : .failure(MissingArguments(arguments: missing))
    }

    public struct MissingArguments: Error, Sendable, Equatable {
        public var arguments: [ScriptArgument]
    }

    public static func slug(forPath path: String) -> String {
        let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        var slug = ""
        for scalar in base.trimmingCharacters(in: .whitespaces).unicodeScalars {
            let isAllowed = ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar)
            let next: Character = isAllowed ? Character(scalar) : "-"
            if next == "-", slug.last == "-" { continue }
            slug.append(next)
        }
        return slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// Whether a directory entry should be considered while scanning script folders.
    public static func isCandidate(fileName: String) -> Bool {
        !fileName.hasPrefix(".") && !fileName.contains(".template.") && fileName != "node_modules"
    }

    // MARK: - Parsing helpers

    private static func metadataPair(_ line: String) -> (String, String)? {
        let trimmed = line.drop { $0.isWhitespace }
        let body: Substring
        if trimmed.hasPrefix("#") {
            body = trimmed.dropFirst()
        } else if trimmed.hasPrefix("//") || trimmed.hasPrefix("--") {
            body = trimmed.dropFirst(2)
        } else {
            return nil
        }
        let rest = body.drop { $0.isWhitespace }
        guard rest.hasPrefix("@raycast.") else { return nil }
        let afterPrefix = rest.dropFirst("@raycast.".count)
        let key = afterPrefix.prefix { $0.isLetter || $0.isNumber }
        guard !key.isEmpty else { return nil }
        let value = afterPrefix.dropFirst(key.count)
        guard value.isEmpty || value.first?.isWhitespace == true else { return nil }
        return (String(key), value.trimmingCharacters(in: .whitespaces))
    }

    static func normalizeRefreshTime(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard let unit = text.last, "smhd".contains(unit),
              let value = Int(text.dropLast().trimmingCharacters(in: .whitespaces)), value > 0
        else { return nil }
        if unit == "s", value < 10 { return "10s" }
        return "\(value)\(unit)"
    }

    static func parseBool(_ raw: String?) -> Bool {
        ["1", "true", "yes"].contains(raw?.trimmingCharacters(in: .whitespaces).lowercased() ?? "")
    }

    private static func resolve(_ path: String, relativeTo directory: String, home: String) -> String {
        let expanded = path.hasPrefix("~/") ? home + path.dropFirst() : path
        let absolute = expanded.hasPrefix("/") ? expanded : (directory as NSString).appendingPathComponent(expanded)
        return (absolute as NSString).standardizingPath
    }

    private static func resolveIcon(_ raw: String, scriptDir: String, home: String) -> Icon? {
        let icon = raw.trimmingCharacters(in: .whitespaces)
        guard !icon.isEmpty else { return nil }
        if icon.lowercased().hasPrefix("https://") { return .remote(icon) }
        if isLikelyEmoji(icon) { return .emoji(icon) }
        let path = resolve(icon, relativeTo: scriptDir, home: home)
        let ext = (path as NSString).pathExtension.lowercased()
        guard ["png", "jpg", "jpeg", "svg", "icns", "pdf"].contains(ext) else { return nil }
        return .file(path: path)
    }

    private static func isLikelyEmoji(_ value: String) -> Bool {
        if value.contains("/") || value.contains("\\") || value.contains(":") { return false }
        // Bare words and file names ("icon", "icon.png") are paths, not emoji.
        if value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-") }) { return false }
        return true
    }

    private static func keywordParts(_ text: String) -> [String] {
        text.lowercased()
            .split { !(("a"..."z").contains($0) || ("0"..."9").contains($0)) }
            .map(String.init)
    }

    /// Relative paths can't collide with absolute ones, which always start with "/".
    static func idPath(_ scriptPath: String, managedFolder: String?) -> String {
        guard let managedFolder else { return scriptPath }
        let base = (managedFolder as NSString).standardizingPath
        let prefix = base.hasSuffix("/") ? base : base + "/"
        return scriptPath.hasPrefix(prefix) ? String(scriptPath.dropFirst(prefix.count)) : scriptPath
    }

    private static func hashID(_ path: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(path.utf8))
        return "script-" + digest.map { String(format: "%02x", $0) }.joined().prefix(16)
    }

    private static func shebang(_ firstLine: String) -> [String] {
        let line = firstLine.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("#!") else { return [] }
        return line.dropFirst(2).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func percentEncode(_ value: String) -> String {
        // Matches JavaScript's encodeURIComponent.
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-_.!~*'()")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

/// One of up to three positional arguments, declared as JSON in `@raycast.argumentN`.
public struct ScriptArgument: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case text, password, dropdown
    }

    public struct Option: Sendable, Hashable {
        public var title: String
        public var value: String
    }

    public var index: Int
    public var kind: Kind
    public var placeholder: String
    public var isRequired: Bool
    public var percentEncoded: Bool
    public var options: [Option]

    static func parse(_ json: String, index: Int) -> ScriptArgument? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let kind = Kind(rawValue: string(object["type"])?.lowercased() ?? "") ?? .text
        let placeholder = string(object["placeholder"]).flatMap { $0.isEmpty ? nil : $0 } ?? "Argument \(index)"
        let isRequired = object["required"] != nil
            ? ScriptCommand.parseBool(string(object["required"]))
            : !ScriptCommand.parseBool(string(object["optional"]))
        var options: [Option] = []
        if kind == .dropdown, let entries = object["data"] as? [[String: Any]] {
            for entry in entries {
                let title = string(entry["title"])
                let value = string(entry["value"])
                guard title != nil || value != nil else { continue }
                options.append(Option(title: title ?? value ?? "", value: value ?? title ?? ""))
            }
        }
        return ScriptArgument(
            index: index,
            kind: kind,
            placeholder: placeholder,
            isRequired: isRequired,
            percentEncoded: ScriptCommand.parseBool(string(object["percentEncoded"])),
            options: options
        )
    }

    private static func string(_ value: Any?) -> String? {
        switch value {
        case let string as String: string.trimmingCharacters(in: .whitespaces)
        case let number as NSNumber:
            CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue
        default: nil
        }
    }
}

/// Captured output of one script run, with the lines the run modes display.
public struct ScriptOutput: Sendable, Equatable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var succeeded: Bool { exitCode == 0 }

    /// stdout then stderr, ANSI color codes removed.
    public var combined: String {
        Self.stripANSI([stdout, stderr].filter { !$0.isEmpty }.joined(separator: "\n"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var lastLine: String { Self.lines(combined).last ?? "" }

    /// What compact/silent modes show: the last line, or a failure note.
    public var message: String {
        let line = lastLine
        return succeeded ? line : (line.isEmpty ? "Script failed" : line)
    }

    public static func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
    }

    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

/// Shortcuts.app shortcuts listed in the root search.
public enum ShortcutCatalog {
    public static let keyPrefix = "shortcut:"

    public static func names(fromListOutput output: String) -> [String] {
        var seen = Set<String>()
        return output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public static func searchItem(name: String) -> SearchItem {
        SearchItem(
            stableKey: keyPrefix + name,
            title: name,
            subtitle: "Shortcut",
            subtype: .scriptCommand,
            keywords: ["shortcut", "shortcuts"],
            target: .command(id: keyPrefix + name)
        )
    }
}
