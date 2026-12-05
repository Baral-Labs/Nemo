import Foundation

/// What a file on disk looks like to the screenshot index: path, size and modification date.
public struct ScreenshotFile: Hashable, Sendable {
    public let path: String
    public let size: Int64
    public let modified: Date

    public init(path: String, size: Int64, modified: Date) {
        self.path = path
        self.size = size
        self.modified = modified
    }

    public var name: String { (path as NSString).lastPathComponent }

    /// Same content as far as the index can tell (a rename keeps size and modification date).
    func sameVersion(as other: ScreenshotFile) -> Bool {
        size == other.size && abs(modified.timeIntervalSince1970 - other.modified.timeIntervalSince1970) < 0.001
    }
}

/// Which files in the screenshots folder get indexed.
public struct ScreenshotFilter: Equatable, Sendable {
    /// Image types worth reading text from. GIFs are included only when small, since big ones are animations.
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif"]
    public static let gifExtension = "gif"
    public static let maxGIFBytes: Int64 = 2_000_000
    /// Anything larger is skipped: it isn't a screenshot and decoding it would be slow.
    public static let maxImageBytes: Int64 = 100_000_000
    /// Prefixes of the file names macOS gives screenshots and screen recordings stills, in English and as localised
    /// on the common macOS languages.
    public static let namePrefixes = ["screenshot", "screen shot", "capture d’écran", "capture d'écran", "bildschirmfoto", "captura de pantalla", "schermafbeelding", "istantanea schermo", "スクリーンショット", "屏幕截图", "螢幕快照", "화면 캡처"]

    /// Index every image in the folder, not only files named like macOS screenshots.
    public var indexAll: Bool

    public init(indexAll: Bool = false) {
        self.indexAll = indexAll
    }

    public func accepts(fileName: String, size: Int64) -> Bool {
        guard !fileName.hasPrefix("."), size > 0, size <= Self.maxImageBytes else { return false }
        let ext = (fileName as NSString).pathExtension.lowercased()
        if ext == Self.gifExtension {
            guard size <= Self.maxGIFBytes else { return false }
        } else if !Self.imageExtensions.contains(ext) {
            return false
        }
        return indexAll || Self.isScreenshotName(fileName)
    }

    public static func isScreenshotName(_ fileName: String) -> Bool {
        let lowered = fileName.precomposedStringWithCanonicalMapping.lowercased()
        return namePrefixes.contains { lowered.hasPrefix($0) }
    }
}

/// Lists the indexable images directly inside a folder (not its subfolders).
public enum ScreenshotScanner {
    /// Throws when the folder can't be listed (missing, or access denied), so a failed scan is never mistaken for an
    /// empty folder that would wipe the index.
    public static func scan(folder: URL, filter: ScreenshotFilter, fileManager: FileManager = .default) throws -> [ScreenshotFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let urls = try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        var files: [ScreenshotFile] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            guard filter.accepts(fileName: url.lastPathComponent, size: size) else { continue }
            files.append(ScreenshotFile(path: url.path(percentEncoded: false), size: size, modified: values.contentModificationDate ?? .distantPast))
        }
        return files
    }
}
