import Foundation
import Testing
@testable import NemoCore

@Suite struct FileSearchTests {
    let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func likePatternEscapesWildcards() {
        #expect(FileSearch.likePattern("budget") == "*budget*")
        #expect(FileSearch.likePattern("a*b?c") == "*a\\*b\\?c*")
    }

    @Test(arguments: [
        ("/Users/v/code/app/node_modules/x/readme.md", true),
        ("/Users/v/.config/foo.txt", true),
        ("/Users/v/Documents/.hidden", true),
        ("/Applications/Safari.app/Contents/Info.plist", true),
        ("/Users/v/Library/Caches/com.x/file", true),
        ("/Users/v/Documents/Budget 2024.xlsx", false),
        ("/Applications/Safari.app", false),
        ("/Users/v/My.Folder/notes.txt", false),
    ])
    func noise(_ path: String, _ expected: Bool) {
        #expect(FileSearch.isNoise(path) == expected)
    }

    @Test func manPagesAreNoise() {
        #expect(FileSearch.isNoise("/usr/share/man/man1/ls.1"))
        #expect(FileSearch.isNoise("/opt/x/share/man/man3/printf.3.gz"))
        #expect(!FileSearch.isNoise("/Users/v/Documents/manual/notes.md"))
        #expect(!FileSearch.isNoise("/Users/v/Documents/manifesto.pdf"))
    }

    @Test func userExclusions() {
        let excluded = FileSearch.normalizeExclusions(["~/Library/Developer/", "  ", "/Applications/Xcode.app", "~"], home: "/Users/v/")
        #expect(excluded == ["/Users/v/Library/Developer", "/Applications/Xcode.app", "/Users/v"])
        let some = Array(excluded.prefix(2))
        #expect(FileSearch.isNoise("/Users/v/Library/Developer/CoreSimulator/x.plist", excluded: some))
        #expect(FileSearch.isNoise("/Applications/Xcode.app", excluded: some))
        #expect(!FileSearch.isNoise("/Applications/Xcode.application-notes.txt", excluded: some))
        #expect(!FileSearch.isNoise("/Users/v/Library/DeveloperNotes.txt", excluded: some))
        let candidates = [FileCandidate(path: "/Library/Developer/SDKs/budget.h"), FileCandidate(path: "/Users/v/budget.txt")]
        let defaults = FileSearch.normalizeExclusions(FileSearch.defaultExcludedFolders, home: "/Users/v")
        #expect(FileSearch.rank(candidates, query: "budget", excluded: defaults).map(\.path) == ["/Users/v/budget.txt"])
    }

    @Test func contentQueryString() {
        #expect(FileSearch.contentQueryString("ab") == nil)
        #expect(FileSearch.contentQueryString("   ") == nil)
        #expect(FileSearch.contentQueryString("quarterly") == #"kMDItemTextContent == "quarterly*"cdw"#)
        #expect(FileSearch.contentQueryString("tax 2024") == #"kMDItemTextContent == "tax*"cdw && kMDItemTextContent == "2024*"cdw"#)
        #expect(FileSearch.contentQueryString(#"say "hi*""#) == #"kMDItemTextContent == "say*"cdw && kMDItemTextContent == "\"hi\*\"*"cdw"#)
        #expect(NSPredicate(fromMetadataQueryString: FileSearch.contentQueryString("tax 2024")!) != nil)
    }

    @Test func contentResultsSkipShownAndNoise() {
        let candidates = [
            FileCandidate(path: "/Users/v/a.txt"),
            FileCandidate(path: "/Users/v/node_modules/b.txt"),
            FileCandidate(path: "/Users/v/c.txt"),
            FileCandidate(path: "/Users/v/folder", isFolder: true),
            FileCandidate(path: "/Users/v/d.txt"),
            FileCandidate(path: "/Users/v/c.txt"),
        ]
        #expect(FileSearch.contentResults(candidates, excludingPaths: ["/Users/v/a.txt"], limit: 2).map(\.path) == ["/Users/v/c.txt", "/Users/v/d.txt"])
    }

    @Test func displayPathAbbreviatesHome() {
        #expect(FileSearch.displayPath("/Users/v/Documents", home: "/Users/v") == "~/Documents")
        #expect(FileSearch.displayPath("/Users/v", home: "/Users/v/") == "~")
        #expect(FileSearch.displayPath("/Users/vk/Documents", home: "/Users/v") == "/Users/vk/Documents")
    }

    @Test func rankingPrefersExactThenPrefixThenWordThenRecency() {
        let candidates = [
            FileCandidate(path: "/a/old-budget-notes.txt", lastUsed: now),
            FileCandidate(path: "/a/subudget.txt", lastUsed: now.addingTimeInterval(10)),
            FileCandidate(path: "/a/budget plan.pdf", lastUsed: now.addingTimeInterval(-100)),
            FileCandidate(path: "/a/b/budget.xlsx", lastUsed: now.addingTimeInterval(-1000)),
            FileCandidate(path: "/a/unrelated.txt", lastUsed: now),
            FileCandidate(path: "/a/node_modules/budget.js", lastUsed: now),
        ]
        let ranked = FileSearch.rank(candidates, query: "Budget").map(\.name)
        #expect(ranked == ["budget.xlsx", "budget plan.pdf", "old-budget-notes.txt", "subudget.txt"])
    }

    @Test func allTermsMustMatchInAnyOrder() {
        let candidates = [
            FileCandidate(path: "/a/2024 tax return.pdf"),
            FileCandidate(path: "/a/tax 2023.pdf"),
        ]
        #expect(FileSearch.rank(candidates, query: "return tax").map(\.name) == ["2024 tax return.pdf"])
    }

    @Test func recencyBreaksTiesThenDepth() {
        let candidates = [
            FileCandidate(path: "/a/b/c/notes.md"),
            FileCandidate(path: "/a/notes.md"),
            FileCandidate(path: "/z/notes.md", lastUsed: now),
        ]
        #expect(FileSearch.rank(candidates, query: "notes").map(\.path) == ["/z/notes.md", "/a/notes.md", "/a/b/c/notes.md"])
    }

    @Test func duplicatesAndLimit() {
        let candidates = (0..<10).map { FileCandidate(path: "/a/file\($0).txt") } + [FileCandidate(path: "/a/file1.txt")]
        let ranked = FileSearch.rank(candidates, query: "file", limit: 5)
        #expect(ranked.count == 5)
        #expect(Set(ranked.map(\.path)).count == 5)
    }

    @Test func searchItemShape() {
        let item = FileCandidate(path: "/Users/v/Documents/Plan.pdf").searchItem(home: "/Users/v")
        #expect(item.title == "Plan.pdf")
        #expect(item.subtitle == "~/Documents")
        #expect(item.target == .file(path: "/Users/v/Documents/Plan.pdf"))
        #expect(item.subtype == .file)
    }
}
