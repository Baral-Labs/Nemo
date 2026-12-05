import Foundation
import Testing
@testable import NemoCore

// Golden fixtures for search ranking.
// Section-assembly tests are ported with the sectioned results UI (Phase 2).

private let now = Date(timeIntervalSince1970: 1_778_976_000) // Date.UTC(2026, 4, 17)

private func candidate(
    query: String,
    id: String,
    title: String,
    subtype: SearchSubtype,
    source: SearchSource? = nil,
    fields: [SearchField]? = nil,
    stableKey: String? = nil,
    sourceQualityBoost: Double = 0,
    freshnessBoost: Double = 0,
    pathLocationBoost: Double = 0,
    noisePenalty: Double = 0,
    depthPenalty: Double = 0,
    rankingState: RankingState = RankingState(),
    pathOrUrl: String? = nil,
    nickname: String? = nil,
    sourceLocation: SourceLocation = #_sourceLocation
) throws -> RankedCandidate {
    let resolvedSource = source ?? {
        switch subtype {
        case .file, .folder: .file
        case .app: .command
        default: .browser
        }
    }()
    let match = try #require(
        SearchRanking.scoreFields(query: query, fields: fields ?? [.label(title)]),
        "\(title) should match \(query)",
        sourceLocation: sourceLocation
    )
    return SearchRanking.scoreCandidate(
        CandidateInput(
            id: id,
            source: resolvedSource,
            subtype: subtype,
            stableKey: stableKey ?? "\(resolvedSource.rawValue):\(id)",
            label: title,
            pathOrUrl: pathOrUrl,
            nickname: nickname,
            match: match,
            sourceQualityBoost: sourceQualityBoost,
            freshnessBoost: freshnessBoost,
            pathLocationBoost: pathLocationBoost,
            noisePenalty: noisePenalty,
            depthPenalty: depthPenalty
        ),
        query: query,
        state: rankingState,
        now: now
    )
}

private func topID(_ candidates: [RankedCandidate]) -> String? {
    SearchRanking.rank(candidates).first?.id
}

@Suite("SearchText")
struct SearchTextTests {
    @Test func normalizesAccentsCaseAndSeparators() {
        #expect(SearchText.normalize("  Café—Crème_Brûlée!! ") == "cafe creme brulee")
        #expect(SearchText.normalize("Spotlight-1.0.23-arm64.dmg") == "spotlight 1 0 23 arm64 dmg")
        #expect(SearchText.compact("Visual Studio Code") == "visualstudiocode")
        #expect(SearchText.tokenize("a  b-c") == ["a", "b", "c"])
        #expect(SearchText.tokenize("---").isEmpty)
    }

    @Test func inputHistoryKeyIsTruncated() {
        #expect(SearchText.inputHistoryKey(String(repeating: "a", count: 200)).count == 120)
    }
}

@Suite("SearchRanking")
struct SearchRankingTests {
    @Test func exactAppWinsOverHistory() throws {
        let q = "Vivaldi"
        let app = try candidate(query: q, id: "app-vivaldi", title: "Vivaldi", subtype: .app)
        let history = try candidate(
            query: q, id: "hist-vivaldi", title: "Vivaldi release notes", subtype: .history,
            fields: [SearchField("https://example.com/vivaldi-release-notes", kind: .url)],
            sourceQualityBoost: 120
        )
        #expect(topID([history, app]) == "app-vivaldi")
    }

    @Test func internalExtensionOutranksHistory() throws {
        let q = "notes"
        let searchNotes = try candidate(
            query: q, id: "ext-search-notes", title: "Search Notes", subtype: .extensionCommand, source: .command
        )
        #expect(searchNotes.matchKind == .tokenPrefix)
        let histories = try [
            ("hist-astryk-test", "Astryk - test - Notes", "https://app.astryk.com/test"),
            ("hist-release-notes", "Spotlight 1.0.23 release notes grammar check", "https://claude.ai/chat/abc"),
            ("hist-pr-notes", "Dictation crash fixes + launcher / notes UX polish", "https://github.com/x/pull/472"),
        ].map { try candidate(query: q, id: $0.0, title: $0.1, subtype: .history, sourceQualityBoost: 200, pathOrUrl: $0.2) }
        #expect(topID(histories + [searchNotes]) == "ext-search-notes")
    }

    @Test func weakKeywordCommandStillOutranksHistory() throws {
        let q = "notes"
        let weak = try candidate(
            query: q, id: "ext-create-note", title: "Create Note", subtype: .extensionCommand, source: .command,
            fields: [.label("Create Note"), SearchField("Quickly capture notes and ideas", kind: .description, weight: 0.7)]
        )
        #expect([.description, .subsequence, .contains, .path].contains(weak.matchKind))
        let strongHistory = try candidate(
            query: q, id: "history-notes", title: "notes.app reference", subtype: .history,
            sourceQualityBoost: 220, pathOrUrl: "https://example.com/notes"
        )
        #expect(topID([strongHistory, weak]) == "ext-create-note")
    }

    @Test func exactFolderWinsOverBookmark() throws {
        let q = "UZH"
        let folder = try candidate(query: q, id: "folder-uzh", title: "UZH", subtype: .folder,
                                   pathLocationBoost: 120, pathOrUrl: "/Users/me/Desktop/UZH")
        let bookmark = try candidate(query: q, id: "bookmark-uzh", title: "UZH Portal", subtype: .bookmark,
                                     sourceQualityBoost: 140)
        #expect(topID([bookmark, folder]) == "folder-uzh")
    }

    @Test func nicknameIsProtectedTierOne() throws {
        let q = "gh"
        let nickname = try candidate(query: q, id: "nick-gh", title: "gh", subtype: .nickname,
                                     fields: [SearchField("gh", kind: .nickname)], nickname: "gh")
        let command = try candidate(query: q, id: "weak-command", title: "GitHub Issues", subtype: .extensionCommand)
        #expect(topID([command, nickname]) == "nick-gh")
    }

    @Test func defaultProtectedTrustOrder() throws {
        let q = "Spotlight"
        let app = try candidate(query: q, id: "app-spotlight", title: "Spotlight", subtype: .app)
        let nickname = try candidate(query: q, id: "nick-spotlight", title: "Spotlight", subtype: .nickname,
                                     fields: [SearchField("Spotlight", kind: .nickname)])
        let file = try candidate(query: q, id: "file-spotlight", title: "Spotlight", subtype: .file,
                                 freshnessBoost: 120, pathLocationBoost: 120)
        let folder = try candidate(query: q, id: "folder-spotlight", title: "Spotlight", subtype: .folder,
                                   freshnessBoost: 120, pathLocationBoost: 120)
        #expect(SearchRanking.rank([folder, file, nickname, app]).map(\.id)
            == ["app-spotlight", "nick-spotlight", "file-spotlight", "folder-spotlight"])
    }

    @Test func exactAppBeatsFreshInstaller() throws {
        let q = "Spotlight"
        let app = try candidate(query: q, id: "app-spotlight", title: "Spotlight", subtype: .app)
        let dmg = try candidate(query: q, id: "file-spotlight-dmg", title: "Spotlight-1.0.23-arm64.dmg", subtype: .file,
                                freshnessBoost: 120, pathLocationBoost: 120)
        #expect(topID([dmg, app]) == "app-spotlight")
    }

    @Test func exactDestinationHistoryBeatsSearchEngineTab() throws {
        let q = "twi"
        let googleTab = try candidate(
            query: q, id: "tab-google-twitch", title: "twitch high cpu usage - Google Search", subtype: .openTab,
            sourceQualityBoost: 220, pathOrUrl: "https://www.google.com/search?q=twitch+high+cpu+usage"
        )
        let history = try candidate(
            query: q, id: "history-twitch", title: "twitch.tv", subtype: .history,
            fields: [SearchField("twitch.tv", kind: .url)], pathOrUrl: "https://www.twitch.tv/"
        )
        #expect(topID([googleTab, history]) == "history-twitch")
    }

    @Test func bookmarkBeatsSameQualityHistory() throws {
        let q = "Google"
        let bookmark = try candidate(query: q, id: "bookmark-google", title: "Google", subtype: .bookmark,
                                     pathOrUrl: "https://www.google.com/")
        let history = try candidate(query: q, id: "history-google-search", title: "Google Search Console",
                                    subtype: .history, sourceQualityBoost: 80,
                                    pathOrUrl: "https://search.google.com/search-console")
        #expect(topID([history, bookmark]) == "bookmark-google")
    }

    @Test func openTabBeatsBookmark() throws {
        let q = "RustCast"
        let bookmark = try candidate(query: q, id: "bookmark-rustcast", title: "RustCast", subtype: .bookmark,
                                     pathOrUrl: "https://rustcast.app/")
        let tab = try candidate(query: q, id: "tab-rustcast", title: "RustCast", subtype: .openTab,
                                pathOrUrl: "https://rustcast.app/")
        #expect(topID([bookmark, tab]) == "tab-rustcast")
    }

    @Test func fuzzySubsequenceMatchesCommand() throws {
        let snippets = try candidate(query: "snipt", id: "system-snippets", title: "Search Snippets",
                                     subtype: .systemCommand, source: .command)
        #expect(snippets.matchKind == .subsequence)
    }

    @Test func dedupeKeepsBestForSameKey() throws {
        let q = "docs"
        let url = "https://example.com/docs"
        let tab = try candidate(query: q, id: "tab-docs", title: "Docs", subtype: .openTab,
                                stableKey: "browser:\(url)", sourceQualityBoost: 160)
        let history = try candidate(query: q, id: "history-docs", title: "Docs", subtype: .history,
                                    stableKey: "browser:\(url)")
        let ranked = SearchRanking.rank([history, tab])
        #expect(ranked.count == 1)
        #expect(ranked.first?.id == "tab-docs")
    }

    @Test func deepNoisyFileLosesToShallowFile() throws {
        let q = "Thing"
        let shallow = try candidate(query: q, id: "file-shallow", title: "Thing.md", subtype: .file,
                                    pathLocationBoost: 120, pathOrUrl: "/Users/me/Desktop/Thing.md")
        let deep = try candidate(query: q, id: "file-deep", title: "Thing.js", subtype: .file,
                                 pathLocationBoost: 30, noisePenalty: 70, depthPenalty: 190,
                                 pathOrUrl: "/Users/me/Desktop/Forks/project/node_modules/pkg/lib/Thing.js")
        #expect(topID([deep, shallow]) == "file-shallow")
    }

    @Test func deepFolderOutranksBrowser() throws {
        let q = "Cast"
        let folder = try candidate(query: q, id: "folder-cast", title: "cast", subtype: .folder,
                                   pathLocationBoost: 20, depthPenalty: 190)
        let browser = try candidate(query: q, id: "tab-casting", title: "CASTING HERA VS SIMPLY", subtype: .openTab,
                                    sourceQualityBoost: 80, pathOrUrl: "https://www.twitch.tv/videos/123")
        #expect(topID([folder, browser]) == "folder-cast")
    }

    @Test func comparatorIsTransitive() throws {
        let q = "cast"
        let command = try candidate(query: q, id: "system-cast-screen", title: "Cast Screen",
                                    subtype: .systemCommand, source: .command)
        let deepFile = try candidate(query: q, id: "file-cast", title: "cast.py", subtype: .file,
                                     pathLocationBoost: 20, noisePenalty: 70, depthPenalty: 190)
        let browser = try candidate(query: q, id: "tab-cast", title: "cast", subtype: .openTab,
                                    fields: [SearchField("cast.com", kind: .url)],
                                    sourceQualityBoost: 200, pathOrUrl: "https://cast.com/")
        for inputs in [[command, deepFile, browser], [browser, deepFile, command], [deepFile, browser, command]] {
            let ranked = SearchRanking.rank(inputs)
            let browserIndex = ranked.firstIndex { $0.isOrganicBrowserResult }
            #expect(browserIndex == ranked.filter { !$0.isOrganicBrowserResult }.count)
            #expect(ranked.last?.id == "tab-cast")
        }
    }

    @Test func shallowFolderBeatsHistory() throws {
        let q = "UZH"
        let folder = try candidate(query: q, id: "folder-uzh", title: "UZH", subtype: .folder, pathLocationBoost: 120)
        let browser = try candidate(query: q, id: "history-uzh", title: "UZH Portal", subtype: .history,
                                    sourceQualityBoost: 140, pathOrUrl: "https://www.uzh.ch/")
        #expect(topID([browser, folder]) == "folder-uzh")
    }

    @Test func freshnessBreaksTie() throws {
        let q = "Report"
        let old = try candidate(query: q, id: "old-report", title: "Report.md", subtype: .file, pathLocationBoost: 120)
        let fresh = try candidate(query: q, id: "fresh-report", title: "Report.md", subtype: .file,
                                  freshnessBoost: 120, pathLocationBoost: 120)
        #expect(topID([old, fresh]) == "fresh-report")
    }

    @Test func adaptiveHistoryLiftsDeepFile() throws {
        let q = "Thing"
        let deepKey = "file:/Users/me/Desktop/Forks/project/node_modules/pkg/lib/Thing.js"
        var state = RankingState()
        for i in 0..<5 {
            state.recordLaunch(stableKey: deepKey, query: q, now: now.addingTimeInterval(Double(i)))
        }
        let shallow = try candidate(query: q, id: "file-shallow", title: "Thing.md", subtype: .file,
                                    stableKey: "file:/Users/me/Desktop/Thing.md", pathLocationBoost: 120,
                                    rankingState: state)
        let deep = try candidate(query: q, id: "file-deep", title: "Thing.js", subtype: .file, stableKey: deepKey,
                                 pathLocationBoost: 30, noisePenalty: 70, depthPenalty: 190, rankingState: state)
        #expect(topID([shallow, deep]) == "file-deep")
    }

    // MARK: Completion

    @Test func completionReturnsCommonPrefix() throws {
        let q = "Rep"
        let ranked = try SearchRanking.rank([
            candidate(query: q, id: "q1", title: "Report_2026_Q1", subtype: .file, pathLocationBoost: 120),
            candidate(query: q, id: "q2", title: "Report_2026_Q2", subtype: .file, pathLocationBoost: 120),
        ])
        #expect(SearchRanking.sharedCompletion(query: q, candidates: ranked) == "Report_2026_Q")
    }

    @Test func completionAddsSingleCharacter() throws {
        let ranked = try SearchRanking.rank([candidate(query: "Code", id: "app-codex", title: "Codex", subtype: .app)])
        #expect(SearchRanking.sharedCompletion(query: "Code", candidates: ranked) == "Codex")
    }

    @Test func completionUsesBrowserTitleToken() throws {
        let q = "atr"
        let ranked = try SearchRanking.rank([
            candidate(query: q, id: "history-atrioc", title: "Atrioc - Twitch", subtype: .history,
                      sourceQualityBoost: 120, pathOrUrl: "https://www.twitch.tv/atrioc"),
        ])
        #expect(SearchRanking.sharedCompletion(query: q, candidates: ranked) == "Atrioc")
    }

    @Test func weakHistoryDoesNotComplete() throws {
        let history = try candidate(query: "ival", id: "history-vivaldi", title: "How to use Vivaldi", subtype: .history)
        #expect(SearchRanking.sharedCompletion(query: "ival", candidates: [history]) == nil)
    }

    @Test func noCompletionAfterTrailingSpace() throws {
        let ranked = try SearchRanking.rank([candidate(query: "Code", id: "app-codex", title: "Codex", subtype: .app)])
        #expect(SearchRanking.sharedCompletion(query: "Code ", candidates: ranked) == nil)
    }
}

@Suite("RankingState")
struct RankingStateTests {
    @Test func recordAccumulatesAndDecays() {
        var state = RankingState()
        state.recordLaunch(stableKey: "app:safari", query: "saf", now: now)
        state.recordLaunch(stableKey: "app:safari", query: "saf", now: now)
        let entry = try! #require(state.entries["app:safari"])
        #expect(entry.useCount == 2)
        #expect(entry.frecencyScore == 2)
        #expect(entry.inputHistory["saf"]?.score == 2)

        // 30 days later the frecency has halved before the new launch is added.
        state.recordLaunch(stableKey: "app:safari", query: "", now: now.addingTimeInterval(30 * 86_400))
        #expect(abs(state.entries["app:safari"]!.frecencyScore - 2) < 1e-9)
    }

    @Test func ignoresEmptyKey() {
        var state = RankingState()
        state.recordLaunch(stableKey: "  ", query: "x", now: now)
        #expect(state.entries.isEmpty)
    }

    @Test func adaptiveBoostMatchesPrefixesBothWays() {
        var state = RankingState()
        state.recordLaunch(stableKey: "k", query: "safari", now: now)
        #expect(state.adaptiveInputBoost(for: "k", query: "saf", now: now) == 95)
        #expect(state.adaptiveInputBoost(for: "k", query: "safari browser", now: now) == 95)
        #expect(state.adaptiveInputBoost(for: "k", query: "chrome", now: now) == 0)
    }

    @Test func pruneDropsStaleEntries() {
        var state = RankingState()
        state.recordLaunch(stableKey: "old", query: "", now: now)
        state.recordLaunch(stableKey: "new", query: "", now: now.addingTimeInterval(400 * 86_400))
        #expect(state.entries.keys.sorted() == ["new"])
    }

    @Test func roundTripsThroughJSON() throws {
        var state = RankingState()
        state.recordLaunch(stableKey: "app:safari", query: "saf", now: now)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("ranking.json")
        try state.save(to: url)
        #expect(RankingState.load(from: url) == state)
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}
