import Foundation
import Testing
@testable import NemoCore

/// A clock that moves one second per reading, so edit order is deterministic.
private final class TickingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: Double = 1_000
    func tick() -> Date {
        lock.lock()
        defer { lock.unlock() }
        seconds += 1
        return Date(timeIntervalSince1970: seconds)
    }
}

private func makeDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "notes-test-\(UUID().uuidString)")
}

private func makeStore(directory: URL = makeDirectory()) throws -> NoteStore {
    let clock = TickingClock()
    return try NoteStore(directory: directory, now: { clock.tick() })
}

struct NoteStoreTests {
    @Test func createsAndReadsBack() throws {
        let store = try makeStore()
        let note = try store.create(body: "# Groceries\nmilk and eggs")
        let read = try #require(try store.note(id: note.id))
        #expect(read.body == "# Groceries\nmilk and eggs")
        #expect(read.title == "Groceries")
        #expect(read.createdAt == note.createdAt)
        #expect(try store.count() == 1)
    }

    @Test func updatesBumpTimestampOnlyOnChange() throws {
        let store = try makeStore()
        let note = try store.create(body: "one")
        let same = try #require(try store.update(id: note.id, body: "one"))
        #expect(same.updatedAt == note.updatedAt)
        let changed = try #require(try store.update(id: note.id, body: "two"))
        #expect(changed.updatedAt > note.updatedAt)
        #expect(changed.createdAt == note.createdAt)
        #expect(try store.note(id: note.id)?.body == "two")
        #expect(try store.update(id: UUID(), body: "x") == nil)
    }

    @Test func appendsOnNewLine() throws {
        let store = try makeStore()
        let note = try store.create(body: "first")
        try store.append(id: note.id, text: "second")
        try store.append(id: note.id, text: "third")
        #expect(try store.note(id: note.id)?.body == "first\nsecond\nthird")
        let empty = try store.create(body: "")
        try store.append(id: empty.id, text: "hello")
        #expect(try store.note(id: empty.id)?.body == "hello")
        let trailing = try store.create(body: "line\n")
        try store.append(id: trailing.id, text: "more")
        #expect(try store.note(id: trailing.id)?.body == "line\nmore")
        #expect(try store.append(id: UUID(), text: "x") == nil)
    }

    @Test func recentIsNewestEditFirst() throws {
        let store = try makeStore()
        let a = try store.create(body: "a")
        let b = try store.create(body: "b")
        let c = try store.create(body: "c")
        try store.update(id: a.id, body: "a2")
        #expect(try store.recent().map(\.id) == [a.id, c.id, b.id])
        #expect(try store.recent(limit: 2).count == 2)
    }

    @Test func searchRanksTitleMatchesFirst() throws {
        let store = try makeStore()
        let body = try store.create(body: "Shopping\nbuy a lamp for the desk")
        let title = try store.create(body: "Lamp ideas\nsomething warm")
        let other = try store.create(body: "Unrelated\nnothing here")
        let hits = try store.search("lamp")
        #expect(hits.map(\.id) == [title.id, body.id])
        #expect(!hits.contains { $0.id == other.id })
        #expect(hits[1].snippet.contains("lamp"))
    }

    @Test func searchMatchesPrefixesAndAllWords() throws {
        let store = try makeStore()
        let a = try store.create(body: "Quarterly planning\nbudget review and hiring")
        _ = try store.create(body: "Budget only")
        #expect(try store.search("plan").map(\.id) == [a.id])
        #expect(try store.search("budget hir").map(\.id) == [a.id])
        #expect(try store.search("budget zebra").isEmpty)
    }

    @Test func searchIgnoresCaseAndDiacritics() throws {
        let store = try makeStore()
        let note = try store.create(body: "Café notes\nCrème brûlée recipe")
        #expect(try store.search("CAFE").map(\.id) == [note.id])
        #expect(try store.search("creme brulee").map(\.id) == [note.id])
    }

    @Test func searchNeutralisesOperatorsAndPunctuation() throws {
        let store = try makeStore()
        let note = try store.create(body: "AND OR NOT notes\nquote \" star * (paren)")
        #expect(try store.search("\"unbalanced").isEmpty)
        #expect(try store.search("AND").map(\.id) == [note.id])
        #expect(try store.search("(paren)").map(\.id) == [note.id])
        #expect(try store.search("title:foo NEAR bar").isEmpty)
        #expect(try store.search("***").count == 1)
    }

    @Test func emptyQueryListsRecent() throws {
        let store = try makeStore()
        let first = try store.create(body: "first\nbody text")
        let second = try store.create(body: "second")
        let hits = try store.search("   ")
        #expect(hits.map(\.id) == [second.id, first.id])
        #expect(hits[1].snippet == "body text")
    }

    @Test func searchTracksEditsAndDeletes() throws {
        let store = try makeStore()
        let note = try store.create(body: "alpha")
        #expect(try store.search("alpha").count == 1)
        try store.update(id: note.id, body: "beta")
        #expect(try store.search("alpha").isEmpty)
        #expect(try store.search("beta").count == 1)
        try store.delete(id: note.id)
        #expect(try store.search("beta").isEmpty)
    }

    @Test func deleteLeavesTombstone() throws {
        let store = try makeStore()
        let note = try store.create(body: "secret plans")
        #expect(try store.delete(id: note.id))
        #expect(try store.note(id: note.id) == nil)
        #expect(try store.count() == 0)
        #expect(try store.recent().isEmpty)
        #expect(!(try store.delete(id: note.id)))
        #expect(try store.update(id: note.id, body: "revived") == nil)
        let tombstone = try #require(try store.tombstones().first)
        #expect(tombstone.id == note.id)
        #expect(tombstone.isDeleted)
        #expect(tombstone.body.isEmpty)
        #expect(tombstone.updatedAt == tombstone.deletedAt)
    }

    @Test func changesIncludeTombstonesInOrder() throws {
        let store = try makeStore()
        let a = try store.create(body: "a")
        let b = try store.create(body: "b")
        let cutoff = try #require(try store.note(id: b.id)).updatedAt
        let c = try store.create(body: "c")
        try store.delete(id: a.id)
        let changes = try store.changes(since: cutoff)
        #expect(changes.map(\.id) == [c.id, a.id])
        #expect(changes.last?.isDeleted == true)
        #expect(try store.changes().count == 3)
    }

    @Test func purgesOldTombstones() throws {
        let store = try makeStore()
        let a = try store.create(body: "a")
        let b = try store.create(body: "b")
        try store.delete(id: a.id)
        try store.delete(id: b.id)
        let cutoff = try #require(try store.tombstones().first).deletedAt!.addingTimeInterval(0.5)
        #expect(try store.purgeTombstones(olderThan: cutoff) == 1)
        #expect(try store.tombstones().map(\.id) == [b.id])
    }

    @Test func rejectsHugeNotes() throws {
        let store = try makeStore()
        let huge = String(repeating: "a", count: NoteStore.maxBodyLength + 1)
        #expect(throws: NoteStoreError.self) { try store.create(body: huge) }
        let note = try store.create(body: "ok")
        #expect(throws: NoteStoreError.self) { try store.update(id: note.id, body: huge) }
        let nearlyFull = try store.create(body: String(repeating: "a", count: NoteStore.maxBodyLength))
        #expect(throws: NoteStoreError.self) { try store.append(id: nearlyFull.id, text: "b") }
        #expect(try store.note(id: nearlyFull.id)?.body.count == NoteStore.maxBodyLength)
    }

    @Test func persistsAcrossReopen() throws {
        let directory = makeDirectory()
        let id: UUID
        do {
            let store = try makeStore(directory: directory)
            id = try store.create(body: "persisted\ntext").id
        }
        let reopened = try makeStore(directory: directory)
        #expect(try reopened.note(id: id)?.body == "persisted\ntext")
        #expect(try reopened.search("persisted").count == 1)
    }

    @Test func recoversFromCorruptDatabase() throws {
        let directory = makeDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "notes.sqlite")
        try Data("this is not a database, just some garbage bytes".utf8).write(to: file)
        let store = try makeStore(directory: directory)
        #expect(try store.count() == 0)
        let note = try store.create(body: "fresh start")
        #expect(try store.search("fresh").map(\.id) == [note.id])
        let siblings = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
        #expect(siblings.contains { $0.contains(".corrupt-") })
    }

    @Test func editorSaveKeepsTextAppendedMeanwhile() throws {
        let store = try makeStore()
        let note = try store.create(body: "Groceries")
        try store.append(id: note.id, text: "- milk")
        let saved = try store.update(id: note.id, body: "Groceries list", basedOn: "Groceries")
        #expect(saved?.body == "Groceries list\n- milk")
        // With no outside change, the editor's text wins as before.
        let again = try store.update(id: note.id, body: "Just this", basedOn: "Groceries list\n- milk")
        #expect(again?.body == "Just this")
    }

    @Test func leavesTheFileAloneWhenItCantBeOpenedForOtherReasons() throws {
        let directory = makeDirectory()
        // A path SQLite can't open (here a folder) is a problem to report, not corruption to discard.
        let blocker = directory.appending(path: "notes.sqlite")
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
        try Data("keep me".utf8).write(to: blocker.appending(path: "inside.txt"))
        #expect(throws: (any Error).self) { try makeStore(directory: directory) }
        let siblings = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
        #expect(!siblings.contains { $0.contains(".corrupt-") })
        #expect(FileManager.default.fileExists(atPath: blocker.appending(path: "inside.txt").path(percentEncoded: false)))
    }

    @Test func recoversFromTruncatedDatabase() throws {
        let directory = makeDirectory()
        do {
            let store = try makeStore(directory: directory)
            for index in 0..<200 { try store.create(body: "note \(index) " + String(repeating: "filler ", count: 50)) }
        }
        let file = directory.appending(path: "notes.sqlite")
        // Fold the WAL into the main file, then damage the middle of it.
        let handle = try FileHandle(forUpdating: file)
        try handle.seek(toOffset: 4096)
        try handle.write(contentsOf: Data(repeating: 0xFF, count: 4096))
        try handle.close()
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path(percentEncoded: false) + suffix) }
        let store = try makeStore(directory: directory)
        #expect(try store.create(body: "after damage").body == "after damage")
    }

    @Test func ignoresRowsWithBadIdentifiers() throws {
        let directory = makeDirectory()
        let store = try makeStore(directory: directory)
        let good = try store.create(body: "good")
        let raw = try SQLiteDatabase(path: directory.appending(path: "notes.sqlite").path(percentEncoded: false), writable: true)
        try raw.run("INSERT INTO notes(id, body, created, updated) VALUES ('not-a-uuid', 'bad', 1, 1)")
        #expect(try store.recent().map(\.id) == [good.id])
    }

    @Test func concurrentWritersDoNotLoseNotes() async throws {
        let store = try makeStore()
        let base = try store.create(body: "log")
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<40 {
                group.addTask {
                    _ = try? store.create(body: "note \(index)")
                    _ = try? store.append(id: base.id, text: "line \(index)")
                    _ = try? store.search("note")
                }
            }
        }
        #expect(try store.count() == 41)
        let lines = try #require(try store.note(id: base.id)).body.split(separator: "\n")
        #expect(lines.count == 41)
        #expect(Set(lines).count == 41)
    }

    @Test func twoStoresShareOneDatabase() async throws {
        let directory = makeDirectory()
        let first = try makeStore(directory: directory)
        let second = try makeStore(directory: directory)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<25 {
                group.addTask { _ = try? first.create(body: "from first \(index)") }
                group.addTask { _ = try? second.create(body: "from second \(index)") }
            }
        }
        #expect(try first.count() == 50)
        #expect(try second.search("second").count == 25)
    }
}

struct NoteTitleTests {
    @Test func derivesTitleFromFirstLine() {
        #expect(Note.title(of: "# Heading\nbody") == "Heading")
        #expect(Note.title(of: "\n\n  Plain first line  \nmore") == "Plain first line")
        #expect(Note.title(of: "### Deep") == "Deep")
        #expect(Note.title(of: "- bullet item") == "bullet item")
        #expect(Note.title(of: "") == Note.untitled)
        #expect(Note.title(of: "  \n \n") == Note.untitled)
        #expect(Note.title(of: "#") == "#")
    }

    @Test func capsLongTitles() {
        let title = Note.title(of: String(repeating: "x", count: 500))
        #expect(title.count == Note.maxTitleLength + 1)
        #expect(title.hasSuffix("…"))
    }

    @Test func previewSkipsTitle() {
        #expect(Note.preview(of: "Title\n\nfirst   line\nsecond") == "first line second")
        #expect(Note.preview(of: "Only a title") == "")
    }

    @Test func keyRoundTrips() {
        let note = Note(body: "x", createdAt: .now, updatedAt: .now)
        #expect(Note.id(fromKey: note.stableKey) == note.id)
        #expect(Note.id(fromKey: "clip:1") == nil)
    }
}

struct FullTextSupportTests {
    @Test func buildsSafeMatchExpressions() {
        #expect(FullTextQuery.match("Hello, World!") == "\"hello\"* AND \"world\"*")
        #expect(FullTextQuery.match("  ") == nil)
        #expect(FullTextQuery.match("\"*(-") == nil)
        #expect(FullTextQuery.match("naïve") == "\"naïve\"*")
        #expect(FullTextQuery.match((0..<30).map { "w\($0)" }.joined(separator: " "))?.components(separatedBy: " AND ").count == 12)
    }

    @Test func snippetsCenterOnTheMatch() throws {
        let text = String(repeating: "lorem ipsum ", count: 20) + "needle" + String(repeating: " dolor sit", count: 20)
        let snippet = try #require(TextSnippet.around(["needle"], in: text, radius: 20))
        #expect(snippet.contains("needle"))
        #expect(snippet.hasPrefix("…") && snippet.hasSuffix("…"))
        #expect(snippet.count < 70)
    }

    @Test func snippetsCollapseWhitespaceAndIgnoreCase() throws {
        let snippet = try #require(TextSnippet.around(["cafe"], in: "A\n\n  Café\tmenu", radius: 30))
        #expect(snippet == "A Café menu")
        #expect(TextSnippet.around(["zzz"], in: "nothing") == nil)
        #expect(TextSnippet.around(["a"], in: "   ") == nil)
    }

    @Test func snippetUsesEarliestMatch() throws {
        let snippet = try #require(TextSnippet.around(["later", "early"], in: "early and later", radius: 50))
        #expect(snippet == "early and later")
    }
}
