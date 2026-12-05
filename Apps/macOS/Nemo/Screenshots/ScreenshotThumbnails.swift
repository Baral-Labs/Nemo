import AppKit
import NemoCore

/// Small row thumbnails for screenshots, made on demand and kept in memory only. They are decoded off the main
/// thread before results are shown, so the launcher's icon lookup is just a cache read.
@MainActor
final class ScreenshotThumbnails {
    static let shared = ScreenshotThumbnails()
    static let keyPrefix = "ss:"

    private let cache = NSCache<NSString, NSImage>()

    init() {
        cache.countLimit = 200
    }

    static func stableKey(path: String) -> String { keyPrefix + path }

    func cached(forKey key: String) -> NSImage? {
        guard key.hasPrefix(Self.keyPrefix) else { return nil }
        return cache.object(forKey: key as NSString)
    }

    /// Decodes thumbnails for `paths` in parallel in the background.
    func prepare(_ paths: [String]) async {
        let missing = paths.filter { cache.object(forKey: Self.stableKey(path: $0) as NSString) == nil }
        guard !missing.isEmpty else { return }
        let images = await withTaskGroup(of: (String, CGImage?).self) { group in
            for path in missing {
                group.addTask(priority: .utility) { (path, ClipboardImage.thumbnail(at: URL(filePath: path), maxPixelSize: 96)) }
            }
            var found: [String: CGImage] = [:]
            for await (path, image) in group {
                if let image { found[path] = image }
            }
            return found
        }
        for (path, image) in images {
            let scale = 22 / CGFloat(max(image.width, image.height, 1))
            let size = NSSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            cache.setObject(NSImage(cgImage: image, size: size), forKey: Self.stableKey(path: path) as NSString)
        }
    }
}
