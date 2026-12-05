import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Image data copied to the clipboard, normalized to PNG for history. Uses ImageIO only, so it is
/// safe to call off the main thread.
public enum ClipboardImage {
    /// Pasteboard types read for images, best first; PNG is stored as-is, others are re-encoded.
    public static let pasteboardTypes = [UTType.png, .tiff, .jpeg, .heic].map(\.identifier)

    /// PNG data and pixel size for `data` (PNG, TIFF, JPEG or HEIC), or `nil` when it isn't an image.
    public static func png(from data: Data) -> (data: Data, width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        if CGImageSourceGetType(source) as String? == UTType.png.identifier {
            return (data, width, height)
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return (output as Data, width, height)
    }

    /// The image at `url` downsampled so its longer side is at most `maxPixelSize`, without keeping
    /// a full-size decoded copy around.
    public static func thumbnail(at url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixelSize, 1),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
