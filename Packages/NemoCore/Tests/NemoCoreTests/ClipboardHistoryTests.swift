import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import NemoCore

struct ClipboardHistoryTests {
    private func makeStore() throws -> ClipboardStore {
        let directory = FileManager.default.temporaryDirectory.appending(path: "clip-test-\(UUID().uuidString)")
        return try ClipboardStore(directory: directory)
    }

    @Test func classifiesText() {
        #expect(ClipboardRules.classify("https://example.com/a?b=1") == .link)
        #expect(ClipboardRules.classify("  #FF8800 ") == .color)
        #expect(ClipboardRules.classify("#abc") == .color)
        #expect(ClipboardRules.classify("#zzz") == .text)
        #expect(ClipboardRules.classify("see https://example.com") == .text)
        #expect(ClipboardRules.classify("example.com") == .text)
        #expect(ClipboardRules.classify("hello") == .text)
    }

    @Test func skipsConcealedAndExcluded() {
        #expect(ClipboardRules.shouldSkip(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"], sourceBundleID: nil, excludedApps: []))
        #expect(ClipboardRules.shouldSkip(types: ["public.utf8-plain-text"], sourceBundleID: "com.bitwarden.desktop", excludedApps: ["com.bitwarden.desktop"]))
        #expect(!ClipboardRules.shouldSkip(types: ["public.utf8-plain-text"], sourceBundleID: "com.apple.Safari", excludedApps: ["com.bitwarden.desktop"]))
    }

    @Test func rejectsBlankText() {
        #expect(ClipboardCapture.text("   \n") == nil)
        #expect(ClipboardCapture.text(String(repeating: "a", count: ClipboardRules.maxTextLength + 1)) == nil)
        #expect(ClipboardCapture.text("hi")?.kind == .text)
    }

    @Test func storesAndDeduplicates() throws {
        let store = try makeStore()
        let start = Date(timeIntervalSince1970: 1_000)
        try store.add(#require(ClipboardCapture.text("first", sourceName: "Notes", date: start)))
        try store.add(#require(ClipboardCapture.text("second", date: start.addingTimeInterval(1))))
        let again = try store.add(#require(ClipboardCapture.text("first", date: start.addingTimeInterval(2))))
        #expect(again?.copyCount == 2)
        #expect(again?.sourceName == "Notes")
        let entries = try store.entries()
        #expect(entries.map(\.text) == ["first", "second"])
        #expect(entries[0].firstCopiedAt == start)
    }

    @Test func storesImages() throws {
        let store = try makeStore()
        let data = Data([1, 2, 3, 4])
        let entry = try #require(try store.add(ClipboardCapture(kind: .image, imageData: data, imageWidth: 10, imageHeight: 20)))
        #expect(entry.title == "Image (10×20)")
        let url = try #require(store.imageURL(for: entry))
        #expect(try Data(contentsOf: url) == data)
        try store.delete(id: entry.id)
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        #expect(try store.entries().isEmpty)
    }

    @Test func pinsSurvivePruneAndClear() throws {
        let store = try makeStore()
        let now = Date(timeIntervalSince1970: 100_000)
        for index in 0..<5 {
            try store.add(#require(ClipboardCapture.text("item \(index)", date: now.addingTimeInterval(Double(index) - 10_000))))
        }
        let oldest = try #require(try store.entries().last)
        try store.setPinned(true, id: oldest.id)
        try store.prune(maxEntries: 2, maxAge: nil, now: now)
        #expect(try store.entries().map(\.text) == ["item 4", "item 3", "item 0"])
        try store.prune(maxEntries: 10, maxAge: 60, now: now)
        #expect(try store.entries().map(\.text) == ["item 0"])
        try store.add(#require(ClipboardCapture.text("new", date: now)))
        try store.clear()
        #expect(try store.entries().map(\.text) == ["item 0"])
        try store.clear(keepPinned: false)
        #expect(try store.entries().isEmpty)
    }

    @Test func titlesAndKeys() {
        let entry = ClipboardEntry(id: 42, kind: .file, text: "/a/b.txt\n/a/c.txt", imageName: nil, imageWidth: 0, imageHeight: 0,
                                   sourceBundleID: nil, sourceName: nil, firstCopiedAt: .now, lastCopiedAt: .now, copyCount: 1, isPinned: false)
        #expect(entry.title == "b.txt and 1 more")
        #expect(ClipboardEntry.id(fromKey: entry.stableKey) == 42)
        var text = entry
        text.kind = .text
        text.text = "  hello   world \nsecond line"
        #expect(text.title == "hello world")
    }

    @Test func searchMatchesAllWords() {
        let make = { (id: Int64, text: String, source: String?) in
            ClipboardEntry(id: id, kind: .text, text: text, imageName: nil, imageWidth: 0, imageHeight: 0, sourceBundleID: nil,
                           sourceName: source, firstCopiedAt: .now, lastCopiedAt: .now, copyCount: 1, isPinned: false)
        }
        let entries = [make(1, "Café order", "Safari"), make(2, "meeting notes", "Notes"), make(3, "cafe notes", nil)]
        #expect(ClipboardSearch.filter(entries, query: "cafe").map(\.id) == [1, 3])
        #expect(ClipboardSearch.filter(entries, query: "notes cafe").map(\.id) == [3])
        #expect(ClipboardSearch.filter(entries, query: "safari").map(\.id) == [1])
        #expect(ClipboardSearch.filter(entries, query: "").count == 3)
    }
}

struct ClipboardImageTests {
    private func encoded(_ type: UTType, width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    @Test func keepsPNGAsIs() throws {
        let png = try encoded(.png, width: 3, height: 2)
        let result = try #require(ClipboardImage.png(from: png))
        #expect(result.data == png)
        #expect(result.width == 3 && result.height == 2)
    }

    @Test func reencodesTIFFAndJPEGAsPNG() throws {
        for type in [UTType.tiff, .jpeg] {
            let result = try #require(ClipboardImage.png(from: encoded(type, width: 4, height: 5)))
            #expect(result.data.starts(with: [0x89, 0x50, 0x4E, 0x47]))
            #expect(result.width == 4 && result.height == 5)
        }
    }

    @Test func rejectsNonImages() {
        #expect(ClipboardImage.png(from: Data("not an image".utf8)) == nil)
        #expect(ClipboardImage.png(from: Data()) == nil)
    }

    @Test func thumbnailIsDownsampledKeepingAspect() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "clip-thumb-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try encoded(.png, width: 400, height: 200).write(to: url)
        let thumbnail = try #require(ClipboardImage.thumbnail(at: url, maxPixelSize: 64))
        #expect(thumbnail.width == 64 && thumbnail.height == 32)
    }

    @Test func thumbnailOfMissingOrInvalidFileIsNil() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "clip-thumb-\(UUID().uuidString).png")
        #expect(ClipboardImage.thumbnail(at: url, maxPixelSize: 64) == nil)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("not an image".utf8).write(to: url)
        #expect(ClipboardImage.thumbnail(at: url, maxPixelSize: 64) == nil)
    }
}
