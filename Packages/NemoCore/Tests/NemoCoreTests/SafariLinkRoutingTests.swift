import Foundation
import Testing
@testable import NemoCore

@Suite struct SafariProfileMatcherTests {
    @Test func matchesSafariProfileWindowTitles() {
        #expect(SafariProfileMatcher.windowMatches(title: "Work — GitHub", profile: "Work"))
        #expect(SafariProfileMatcher.windowMatches(title: "work – Start Page", profile: "Work"))
        #expect(!SafariProfileMatcher.windowMatches(title: "Work - Mail", profile: "Work"))
        #expect(SafariProfileMatcher.windowMatches(title: "Personal", profile: "Personal"))
        #expect(!SafariProfileMatcher.windowMatches(title: "Workspace — GitHub", profile: "Work"))
        #expect(!SafariProfileMatcher.windowMatches(title: "Start Page", profile: "Personal"))
    }

    @Test func bestMatchingWindowReusesUnprefixedWindowForDefaultProfileOnly() {
        let titles = ["Work — GitHub", "Apple — Start Page"]
        let knownProfiles = ["Personal", "Work"]

        #expect(
            SafariProfileMatcher.bestMatchingWindowIndex(
                titles: titles,
                profile: "Work",
                defaultProfile: "Personal",
                knownProfiles: knownProfiles
            ) == 0
        )
        #expect(
            SafariProfileMatcher.bestMatchingWindowIndex(
                titles: titles,
                profile: "Personal",
                defaultProfile: "Personal",
                knownProfiles: knownProfiles
            ) == 1
        )
        #expect(
            SafariProfileMatcher.bestMatchingWindowIndex(
                titles: titles,
                profile: "Client",
                defaultProfile: "Personal",
                knownProfiles: knownProfiles
            ) == nil
        )
        // Explicit profile-prefixed match beats an earlier unprefixed window.
        #expect(
            SafariProfileMatcher.bestMatchingWindowIndex(
                titles: ["Apple", "Personal — Docs"],
                profile: "Personal",
                defaultProfile: "Personal",
                knownProfiles: knownProfiles
            ) == 1
        )
    }

    @Test func onlyExplicitWindowsAreSafeBeforeDiscovery() {
        let titles = ["Start Page", "Work — Mail"]
        #expect(SafariProfileMatcher.bestMatchingWindowIndex(titles: titles, profile: "Work") == 1)
        #expect(SafariProfileMatcher.bestMatchingWindowIndex(titles: titles, profile: "Home", defaultProfile: "Home") == nil)
        #expect(SafariProfileMatcher.bestMatchingWindowIndex(
            titles: titles, profile: "Home", defaultProfile: "Home", knownProfiles: ["Work", "Home"]
        ) == 0)
    }

    @Test func matchesDirectFileMenuProfileItems() {
        let candidates: [SafariProfileMatcher.MenuCandidate] = [
            .init(title: "New Personal Window", isInNewWindowSubmenu: false),
            .init(title: "New Work Window", isInNewWindowSubmenu: false),
            .init(title: "New Private Window", isInNewWindowSubmenu: false),
            .init(title: "New Tab", isInNewWindowSubmenu: false),
        ]

        #expect(SafariProfileMatcher.matchMenuItem(in: candidates, profile: "Work") == .matched(index: 1))
        #expect(SafariProfileMatcher.matchMenuItem(in: candidates, profile: "personal") == .matched(index: 0))
        #expect(
            SafariProfileMatcher.matchMenuItem(in: candidates, profile: "Client")
                == .notFound(availableProfiles: ["Personal", "Work"])
        )
    }

    @Test func matchesSubmenuProfileItems() {
        let candidates: [SafariProfileMatcher.MenuCandidate] = [
            .init(title: "Personal", isInNewWindowSubmenu: true),
            .init(title: "Work", isInNewWindowSubmenu: true),
            .init(title: "New Private Window", isInNewWindowSubmenu: false),
        ]

        #expect(SafariProfileMatcher.matchMenuItem(in: candidates, profile: "Work") == .matched(index: 1))
        #expect(SafariProfileMatcher.matchMenuItem(in: candidates, profile: "Personal") == .matched(index: 0))
        #expect(
            SafariProfileMatcher.matchMenuItem(in: candidates, profile: "Private")
                == .matched(index: 2)
        )
    }

    @Test func fallsBackToNewWindowOnlyWhenSafariHasNoProfiles() {
        let singleProfileCandidates: [SafariProfileMatcher.MenuCandidate] = [
            .init(title: "New Window", isInNewWindowSubmenu: false),
            .init(title: "New Private Window", isInNewWindowSubmenu: false),
        ]

        #expect(
            SafariProfileMatcher.matchMenuItem(
                in: singleProfileCandidates,
                profile: "Personal",
                defaultProfile: "Personal"
            ) == .matched(index: 0)
        )
        #expect(
            SafariProfileMatcher.matchMenuItem(
                in: singleProfileCandidates,
                profile: "Work",
                defaultProfile: "Personal"
            ) == .notFound(availableProfiles: [])
        )
    }

    @Test func listsDetectedProfilesWithoutGenericWindowItems() {
        let candidates: [SafariProfileMatcher.MenuCandidate] = [
            .init(title: "New Work Window", isInNewWindowSubmenu: false),
            .init(title: "Personal", isInNewWindowSubmenu: true),
            .init(title: "New Work Window", isInNewWindowSubmenu: false),
            .init(title: "New Window", isInNewWindowSubmenu: false),
            .init(title: "New Private Window", isInNewWindowSubmenu: false),
        ]

        #expect(
            SafariProfileMatcher.availableProfiles(in: candidates) == ["Work", "Personal"]
        )
    }
}
