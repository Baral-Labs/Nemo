import Foundation
import Testing
@testable import NemoCore

@Suite struct SafariLinkRoutingTests {
    @Test func matchesDomainsAndSubdomains() {
        let rule = SafariLinkRoutingRule(website: "github.com", profile: "Work")

        #expect(rule.matches(URL(string: "https://github.com")!))
        #expect(rule.matches(URL(string: "https://gist.github.com/vktt")!))
        #expect(!rule.matches(URL(string: "https://notgithub.com")!))
        #expect(!rule.matches(URL(string: "nemo://open")!))
    }

    @Test func acceptsWebsiteURLs() {
        let rule = SafariLinkRoutingRule(website: "https://work.example.com/docs", profile: "Work")

        #expect(rule.matches(URL(string: "https://work.example.com/inbox")!))
    }

    @Test func subdomainWildcardExcludesRootDomain() {
        let rule = SafariLinkRoutingRule(website: "*.example.com", profile: "Work")

        #expect(rule.matches(URL(string: "https://docs.example.com")!))
        #expect(!rule.matches(URL(string: "https://example.com")!))
    }

    @Test func firstEnabledRuleWins() {
        let rules = [
            SafariLinkRoutingRule(website: "example.com", profile: "Disabled", enabled: false),
            SafariLinkRoutingRule(website: "example.com", profile: "Work"),
            SafariLinkRoutingRule(website: "example.com", profile: "Personal"),
        ]
        let configuration = SafariLinkRoutingConfiguration(defaultProfile: "Personal", rules: rules)

        #expect(configuration.profile(for: URL(string: "https://example.com")!) == "Work")
    }

    @Test func unmatchedAndBlankProfilesUseDefault() {
        let configuration = SafariLinkRoutingConfiguration(
            defaultProfile: "  Research  ",
            rules: [SafariLinkRoutingRule(website: "work.example", profile: " ")]
        )

        #expect(configuration.profile(for: URL(string: "https://elsewhere.example")!) == "Research")
        #expect(configuration.profile(for: URL(string: "https://work.example/task")!) == "Research")
    }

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
