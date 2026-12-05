import Foundation
import Testing
@testable import NemoCore

private func makeDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "shots-test-\(UUID().uuidString)")
}

private func file(_ name: String, size: Int64 = 1000, modified: Double = 1_000, folder: String = "/Users/me/Desktop") -> ScreenshotFile {
    ScreenshotFile(path: "\(folder)/\(name)", size: size, modified: Date(timeIntervalSince1970: modified))
}

struct ScreenshotFilterTests {
    @Test func acceptsMacOSScreenshotNames() {
        let filter = ScreenshotFilter()
        #expect(filter.accepts(fileName: "Screenshot 2025-01-02 at 10.11.12.png", size: 5000))
        #expect(filter.accepts(fileName: "Screen Shot 2020-01-02 at 10.11.12 AM.png", size: 5000))
        #expect(filter.accepts(fileName: "screenshot.JPG", size: 5000))
        #expect(filter.accepts(fileName: "Bildschirmfoto 2025-01-02.png", size: 5000))
        #expect(!filter.accepts(fileName: "holiday.png", size: 5000))
        #expect(!filter.accepts(fileName: "notes.txt", size: 5000))
        #expect(!filter.accepts(fileName: "Screenshot 1.pdf", size: 5000))
    }

    @Test func indexAllAcceptsAnyImage() {
        let filter = ScreenshotFilter(indexAll: true)
        for name in ["holiday.png", "a.jpg", "b.jpeg", "c.HEIC", "d.tiff", "e.tif"] {
            #expect(filter.accepts(fileName: name, size: 5000), "\(name)")
        }
        #expect(!filter.accepts(fileName: "doc.pdf", size: 5000))
        #expect(!filter.accepts(fileName: "movie.mov", size: 5000))
    }

    @Test func skipsHiddenEmptyAndHugeFiles() {
        let filter = ScreenshotFilter(indexAll: true)
        #expect(!filter.accepts(fileName: ".hidden.png", size: 5000))
        #expect(!filter.accepts(fileName: "empty.png", size: 0))
        #expect(!filter.accepts(fileName: "huge.png", size: ScreenshotFilter.maxImageBytes + 1))
    }

    @Test func gifsOnlyWhenSmall() {
        let filter = ScreenshotFilter(indexAll: true)
        #expect(filter.accepts(fileName: "icon.gif", size: 10_000))
        #expect(!filter.accepts(fileName: "animation.gif", size: ScreenshotFilter.maxGIFBytes + 1))
    }

    @Test func scansOnlyDirectChildren() throws {
        let folder = makeDirectory()
        let sub = folder.appending(path: "Screenshot nested")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(repeating: 1, count: 10).write(to: folder.appending(path: "Screenshot a.png"))
        try Data(repeating: 1, count: 10).write(to: folder.appending(path: "other.png"))
        try Data(repeating: 1, count: 10).write(to: folder.appending(path: "readme.txt"))
        try Data(repeating: 1, count: 10).write(to: sub.appending(path: "Screenshot b.png"))
        try Data(repeating: 1, count: 10).write(to: folder.appending(path: ".Screenshot hidden.png"))
        #expect(try ScreenshotScanner.scan(folder: folder, filter: ScreenshotFilter()).map(\.name) == ["Screenshot a.png"])
        #expect(Set(try ScreenshotScanner.scan(folder: folder, filter: ScreenshotFilter(indexAll: true)).map(\.name)) == ["Screenshot a.png", "other.png"])
        #expect(throws: (any Error).self) { try ScreenshotScanner.scan(folder: folder.appending(path: "missing"), filter: ScreenshotFilter()) }
    }
}

struct ScreenshotDiffTests {
    @Test func emptyIndexIndexesEverythingNewestFirst() {
        let old = file("Screenshot old.png", modified: 100)
        let new = file("Screenshot new.png", modified: 200)
        let plan = ScreenshotDiff.plan(indexed: [], onDisk: [old, new])
        #expect(plan.toIndex == [new, old])
        #expect(plan.toRemove.isEmpty && plan.renames.isEmpty)
    }

    @Test func unchangedFilesAreSkipped() {
        let a = file("Screenshot a.png")
        #expect(ScreenshotDiff.plan(indexed: [a], onDisk: [a]).isEmpty)
    }

    @Test func changedSizeOrDateIsReindexed() {
        let a = file("Screenshot a.png")
        let bigger = file("Screenshot a.png", size: 2000)
        let later = file("Screenshot a.png", modified: 5000)
        #expect(ScreenshotDiff.plan(indexed: [a], onDisk: [bigger]).toIndex == [bigger])
        #expect(ScreenshotDiff.plan(indexed: [a], onDisk: [later]).toIndex == [later])
    }

    @Test func deletedFilesAreRemoved() {
        let a = file("Screenshot a.png")
        let b = file("Screenshot b.png")
        let plan = ScreenshotDiff.plan(indexed: [a, b], onDisk: [a])
        #expect(plan.toRemove == [b.path])
        #expect(plan.toIndex.isEmpty)
    }

    @Test func renameKeepsTextInsteadOfReindexing() {
        let old = file("Screenshot a.png", size: 321, modified: 77)
        let renamed = file("invoice.png", size: 321, modified: 77)
        let plan = ScreenshotDiff.plan(indexed: [old], onDisk: [renamed])
        #expect(plan.renames == [.init(from: old.path, to: renamed.path)])
        #expect(plan.toIndex.isEmpty && plan.toRemove.isEmpty)
    }

    @Test func movedToAnotherFolderCountsAsRename() {
        let old = file("Screenshot a.png", folder: "/Users/me/Desktop")
        let moved = file("Screenshot a.png", folder: "/Users/me/Pictures")
        #expect(ScreenshotDiff.plan(indexed: [old], onDisk: [moved]).renames.count == 1)
    }

    @Test func lookalikeFilesAreMatchedOneToOne() {
        let a = file("Screenshot a.png", size: 9, modified: 5)
        let b = file("Screenshot b.png", size: 9, modified: 5)
        let c = file("c.png", size: 9, modified: 5)
        let d = file("d.png", size: 9, modified: 5)
        let e = file("e.png", size: 9, modified: 5)
        let plan = ScreenshotDiff.plan(indexed: [a, b], onDisk: [c, d, e])
        #expect(plan.renames.count == 2)
        #expect(plan.toIndex.count == 1)
        #expect(plan.toRemove.isEmpty)
    }

    @Test func narrowedFilterRemovesEntries() {
        let a = file("Screenshot a.png")
        let b = file("holiday.png")
        let filter = ScreenshotFilter()
        let onDisk = [a, b].filter { filter.accepts(fileName: $0.name, size: $0.size) }
        #expect(ScreenshotDiff.plan(indexed: [a, b], onDisk: onDisk).toRemove == [b.path])
    }
}

struct ScreenshotIndexStoreTests {
    private func makeStore(directory: URL = makeDirectory()) throws -> ScreenshotIndexStore {
        try ScreenshotIndexStore(directory: directory)
    }

    @Test func storesAndFindsText() throws {
        let store = try makeStore()
        try store.upsert(file("Screenshot a.png"), text: "Invoice number 4821 due on Friday")
        try store.upsert(file("Screenshot b.png", modified: 2000), text: "Meeting agenda for Monday")
        let hits = try store.search("invoice 48")
        #expect(hits.map(\.screenshot.name) == ["Screenshot a.png"])
        #expect(hits.first?.snippet.contains("Invoice") == true)
        #expect(try store.count() == 2)
    }

    @Test func requiresEveryWord() throws {
        let store = try makeStore()
        try store.upsert(file("Screenshot a.png"), text: "alpha beta")
        try store.upsert(file("Screenshot b.png"), text: "alpha gamma")
        #expect(try store.search("alpha beta").count == 1)
        #expect(try store.search("alpha").count == 2)
        #expect(try store.search("delta").isEmpty)
    }

    @Test func matchesFileNames() throws {
        let store = try makeStore()
        try store.upsert(file("Screenshot 2025-01-02 at 10.11.12.png"), text: "nothing relevant")
        #expect(try store.search("2025-01-02").count == 1)
    }

    @Test func ranksBetterMatchesFirstThenNewer() throws {
        let store = try makeStore()
        try store.upsert(file("Screenshot a.png", modified: 100), text: "error")
        try store.upsert(file("Screenshot b.png", modified: 300), text: "a long page of unrelated words with the word error somewhere in the middle of many other words here")
        let hits = try store.search("error")
        #expect(hits.map(\.screenshot.name) == ["Screenshot a.png", "Screenshot b.png"])
        try store.upsert(file("Screenshot c.png", modified: 900), text: "error")
        #expect(try store.search("error").first?.screenshot.name == "Screenshot c.png")
    }

    @Test func snippetsSitAroundTheMatch() throws {
        let store = try makeStore()
        let text = String(repeating: "filler words ", count: 30) + "password reset link " + String(repeating: "more filler ", count: 30)
        try store.upsert(file("Screenshot a.png"), text: text)
        let snippet = try #require(try store.search("reset").first).snippet
        #expect(snippet.contains("reset"))
        #expect(snippet.hasPrefix("…") && snippet.hasSuffix("…"))
        #expect(snippet.count < 200)
    }

    @Test func upsertReplacesText() throws {
        let store = try makeStore()
        let a = file("Screenshot a.png")
        try store.upsert(a, text: "old words")
        try store.upsert(file("Screenshot a.png", size: 2000, modified: 2000), text: "new words")
        #expect(try store.search("old").isEmpty)
        #expect(try store.search("new").count == 1)
        #expect(try store.count() == 1)
        #expect(try store.screenshot(path: a.path)?.file.size == 2000)
    }

    @Test func failedImagesAreRememberedButNotSearchable() throws {
        let store = try makeStore()
        let a = file("Screenshot a.png")
        try store.upsert(a, text: "ignored", failed: true)
        #expect(try store.count() == 0)
        #expect(try store.search("ignored").isEmpty)
        #expect(try store.recent().isEmpty)
        #expect(try store.files() == [a])
        #expect(ScreenshotDiff.plan(indexed: try store.files(), onDisk: [a]).isEmpty)
    }

    @Test func emptyQueryListsNewestFirst() throws {
        let store = try makeStore()
        try store.upsert(file("Screenshot a.png", modified: 100), text: "one")
        try store.upsert(file("Screenshot b.png", modified: 200), text: "two")
        #expect(try store.search("   ").map(\.screenshot.name) == ["Screenshot b.png", "Screenshot a.png"])
        #expect(try store.search("   ", limit: 1).count == 1)
    }

    @Test func imagesWithoutTextStayListed() throws {
        let store = try makeStore()
        try store.upsert(file("Screenshot a.png"), text: "")
        #expect(try store.recent().count == 1)
        #expect(try store.search("anything").isEmpty)
    }

    @Test func removeAndClear() throws {
        let store = try makeStore()
        let a = file("Screenshot a.png"), b = file("Screenshot b.png")
        try store.upsert(a, text: "findme")
        try store.upsert(b, text: "findme")
        try store.remove(paths: [a.path, "/missing.png"])
        #expect(try store.search("findme").map(\.screenshot.path) == [b.path])
        try store.clear()
        #expect(try store.count() == 0)
        #expect(try store.search("findme").isEmpty)
        #expect(try store.lastIndexed() == nil)
    }

    @Test func renameKeepsTextAndUpdatesName() throws {
        let store = try makeStore()
        let a = file("Screenshot a.png")
        try store.upsert(a, text: "quarterly numbers")
        try store.rename(from: a.path, to: "/Users/me/Desktop/budget.png")
        let hits = try store.search("quarterly")
        #expect(hits.map(\.screenshot.path) == ["/Users/me/Desktop/budget.png"])
        #expect(try store.search("budget").count == 1)
        #expect(try store.search("Screenshot").isEmpty)
    }

    @Test func appliesAPlan() throws {
        let store = try makeStore()
        let a = file("Screenshot a.png"), b = file("Screenshot b.png", size: 5, modified: 5)
        try store.upsert(a, text: "alpha")
        try store.upsert(b, text: "beta")
        let moved = file("renamed.png", size: 5, modified: 5)
        let plan = ScreenshotDiff.plan(indexed: try store.files(), onDisk: [moved])
        try store.apply(plan)
        #expect(try store.files() == [moved])
        #expect(try store.search("beta").count == 1)
        #expect(try store.search("alpha").isEmpty)
    }

    @Test func survivesSpecialCharactersInQueries() throws {
        let store = try makeStore()
        try store.upsert(file("Screenshot a.png"), text: "say \"hello\" (world) AND OR NOT *")
        for query in ["\"", "(", "AND", "hello\"", "*", "NEAR(", "col:x", "'; DROP TABLE shots; --"] {
            _ = try store.search(query)
        }
        #expect(try store.search("hello world").count == 1)
    }

    @Test func persistsAcrossOpens() throws {
        let directory = makeDirectory()
        do {
            let store = try makeStore(directory: directory)
            try store.upsert(file("Screenshot a.png"), text: "persistent words")
        }
        let reopened = try makeStore(directory: directory)
        #expect(try reopened.search("persistent").count == 1)
        #expect(try reopened.lastIndexed() != nil)
    }

    @Test func corruptDatabaseIsReplaced() throws {
        let directory = makeDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("this is not a database".utf8).write(to: directory.appending(path: "screenshots.sqlite"))
        let store = try makeStore(directory: directory)
        try store.upsert(file("Screenshot a.png"), text: "fresh start")
        #expect(try store.search("fresh").count == 1)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
        #expect(names.contains { $0.contains(".corrupt-") })
    }

    @Test func concurrentUseIsSafe() async throws {
        let store = try makeStore()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<8 {
                group.addTask {
                    for item in 0..<25 {
                        try? store.upsert(file("Screenshot \(index)-\(item).png", modified: Double(item)), text: "concurrent token\(index) shared")
                        _ = try? store.search("shared")
                    }
                }
            }
        }
        #expect(try store.count() == 200)
        #expect(try store.search("shared", limit: 500).count == 200)
        #expect(try store.search("token3").count == 25)
    }

    @Test func capsHugeText() throws {
        let store = try makeStore()
        try store.upsert(file("Screenshot a.png"), text: String(repeating: "word ", count: 100_000))
        let stored = try #require(try store.screenshot(path: file("Screenshot a.png").path))
        #expect(stored.text.count == ScreenshotIndexStore.maxTextLength)
    }
}
