import Foundation
import Testing
@testable import NemoCore

/// Fast paths must agree exactly with the reference implementations they shortcut.
@Suite("SearchIndex")
struct SearchIndexTests {
    struct SplitMix {
        var state: UInt64
        mutating func next(_ upperBound: Int) -> Int {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Int((z ^ (z >> 31)) % UInt64(upperBound))
        }
    }

    static func randomStrings(seed: UInt64, alphabet: String, count: Int = 3000) -> [String] {
        let chars = Array(alphabet)
        var rng = SplitMix(state: seed)
        return (0..<count).map { _ in
            String((0..<rng.next(14)).map { _ in chars[rng.next(chars.count)] })
        }
    }

    @Test func looksUpItemsByKeyKeepingTheFirstDuplicate() {
        let index = SearchIndex([
            SearchItem(stableKey: "a", title: "First", subtype: .extensionCommand, target: .command(id: "a")),
            SearchItem(stableKey: "b", title: "B", subtype: .extensionCommand, target: .command(id: "b")),
            SearchItem(stableKey: "a", title: "Second", subtype: .extensionCommand, target: .command(id: "a")),
        ])
        #expect(index.item(withKey: "a")?.title == "First")
        #expect(index.item(withKey: "b")?.title == "B")
        #expect(index.item(withKey: "missing") == nil)
    }

    @Test func asciiNormalizeMatchesUnicodePath() {
        let alphabet = "aAbBzZmM09 5\t\n-_.:/&'\"!@#~`\u{7F}\u{01}"
        for value in Self.randomStrings(seed: 1, alphabet: alphabet) {
            #expect(SearchText.normalizeASCII(value) == SearchText.normalizeUnicode(value), "\(value.debugDescription)")
        }
        #expect(SearchText.normalizeASCII("café") == nil)
        #expect(SearchText.normalize("  Café–Crème ") == "cafe creme")
    }

    @Test func asciiCamelInitialsMatchRegex() {
        let alphabet = "aAbBXYZxyz019 -_./"
        for value in Self.randomStrings(seed: 2, alphabet: alphabet) + ["XMLHttpRequest", "iOS17SDK", "ABCdef", "A", "aB"] {
            #expect(SearchRanking.asciiCamelInitials(value) == SearchRanking.regexCamelInitials(value), "\(value.debugDescription)")
        }
        #expect(SearchRanking.asciiCamelInitials("Ünïcode") == nil)
        #expect(SearchRanking.camelInitials("XMLHttpRequest") == "xhr")
    }

    @Test func indexedSearchMatchesReferenceScoring() {
        let items = [
            SearchItem(stableKey: "a", title: "Sleep Timer", subtitle: "Power", subtype: .systemCommand,
                       alternateNames: ["Nap"], keywords: ["suspend"], target: .command(id: "a")),
            SearchItem(stableKey: "b", title: "Slack", subtype: .app, target: .command(id: "b")),
            SearchItem(stableKey: "c", title: "Notes", subtype: .app, alternateNames: ["Notes"], target: .command(id: "c")),
        ]
        let aliases = ["a": "sl", "c": " - "]
        let index = SearchIndex(items)
        let now = Date(timeIntervalSince1970: 1_778_976_000)
        for query in ["sl", "nap", "sus", "notes", "pow", "st"] {
            let indexed = SearchEngine.search(query, in: index, aliases: aliases, now: now)
            let reference = items.compactMap { item -> (String, FieldMatch)? in
                let fields = SearchEngine.fields(for: item, alias: aliases[item.stableKey])
                return SearchRanking.scoreFields(query: query, fields: fields).map { (item.stableKey, $0) }
            }
            #expect(Set(indexed.map(\.item.stableKey)) == Set(reference.map(\.0)), "\(query)")
            for result in indexed {
                let expected = reference.first { $0.0 == result.item.stableKey }?.1
                #expect(result.ranking?.matchKind == expected?.kind, "\(query)")
            }
        }
        let aliased = SearchEngine.search("sl", in: index, aliases: aliases, now: now).first { $0.item.stableKey == "a" }
        #expect(aliased?.ranking?.matchKind == .aliasExact)
    }
}
