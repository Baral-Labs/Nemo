import Foundation
import Testing
@testable import NemoCore

@Suite struct FocusTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func parsesCommands() {
        #expect(FocusCommandParser.parse("25m", now: t0) == .start(seconds: 1500))
        #expect(FocusCommandParser.parse("1h") == .start(seconds: 3600))
        #expect(FocusCommandParser.parse("1h30m") == .start(seconds: 5400))
        #expect(FocusCommandParser.parse("") == .startDefault)
        #expect(FocusCommandParser.parse("end") == .end)
        #expect(FocusCommandParser.parse("STOP") == .end)
        #expect(FocusCommandParser.parse("banana") == nil)
    }

    @Test func sessionStateMachine() throws {
        var tracker = FocusTracker()
        #expect(!tracker.isActive)
        #expect(tracker.end() == nil)
        #expect(tracker.start(seconds: 0, now: t0) == nil)
        #expect(tracker.start(seconds: 13 * 3600, now: t0) == nil)
        let session = tracker.start(seconds: 1500, now: t0)!
        #expect(tracker.isActive(at: t0.addingTimeInterval(1499)))
        #expect(session.remaining(at: t0.addingTimeInterval(500)) == 1000)
        #expect(tracker.expire(at: t0.addingTimeInterval(1499)) == nil)
        #expect(tracker.expire(at: t0.addingTimeInterval(1500))?.id == session.id)
        #expect(!tracker.isActive)
        #expect(tracker.expire(at: t0.addingTimeInterval(9999)) == nil)
    }

    @Test func manualEndAndReplacement() throws {
        var tracker = FocusTracker()
        let first = tracker.start(seconds: 600, now: t0)!
        let second = tracker.start(seconds: 1200, now: t0.addingTimeInterval(10))!
        #expect(first.id != second.id)
        #expect(tracker.end()?.id == second.id)
        #expect(!tracker.isActive)
    }

    @Test func sessionSurvivesRelaunchAndExpiresIfOverdue() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "focus-\(UUID().uuidString)/focus.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = JSONFileStore<FocusTracker>(url: url)
        var tracker = FocusTracker()
        tracker.start(seconds: 600, now: t0)
        store.save(tracker)
        var loaded = try #require(store.load())
        #expect(loaded == tracker)
        #expect(loaded.isActive(at: t0.addingTimeInterval(300)))
        #expect(loaded.expire(at: t0.addingTimeInterval(601)) != nil)
        #expect(!loaded.isActive)
    }

    @Test func matchesDomainsAndSubdomains() {
        let blocked = ["facebook.com", "News.Ycombinator.com", "https://www.reddit.com/r/all"]
        #expect(DomainMatcher.blockedDomain(for: "https://facebook.com/", in: blocked) == "facebook.com")
        #expect(DomainMatcher.blockedDomain(for: "https://WWW.Facebook.COM/home?x=1", in: blocked) == "facebook.com")
        #expect(DomainMatcher.blockedDomain(for: "https://m.facebook.com:8443/", in: blocked) == "facebook.com")
        #expect(DomainMatcher.blockedDomain(for: "https://facebook.com./", in: blocked) == "facebook.com")
        #expect(DomainMatcher.blockedDomain(for: "https://news.ycombinator.com/item?id=1", in: blocked) == "news.ycombinator.com")
        #expect(DomainMatcher.blockedDomain(for: "https://old.reddit.com", in: blocked) == "reddit.com")
        #expect(DomainMatcher.blockedDomain(for: "reddit.com", in: blocked) == "reddit.com")
    }

    @Test func rejectsLookalikeDomains() {
        let blocked = ["facebook.com"]
        #expect(DomainMatcher.blockedDomain(for: "https://notfacebook.com", in: blocked) == nil)
        #expect(DomainMatcher.blockedDomain(for: "https://facebook.com.evil.com", in: blocked) == nil)
        #expect(DomainMatcher.blockedDomain(for: "https://evil.com/facebook.com", in: blocked) == nil)
        #expect(DomainMatcher.blockedDomain(for: "https://evil.com/?u=facebook.com", in: blocked) == nil)
        #expect(DomainMatcher.blockedDomain(for: "https://facebook.com@evil.com/", in: blocked) == nil)
        #expect(DomainMatcher.blockedDomain(for: "https://facebook.co", in: blocked) == nil)
        #expect(DomainMatcher.blockedDomain(for: "about:blank", in: blocked) == nil)
        #expect(DomainMatcher.blockedDomain(for: "", in: blocked) == nil)
    }

    @Test func normalizesUserInput() {
        #expect(DomainMatcher.normalize("https://www.Example.com/path") == "example.com")
        #expect(DomainMatcher.normalize("  example.com ") == "example.com")
        #expect(DomainMatcher.normalize("sub.example.com:80") == "sub.example.com")
        #expect(DomainMatcher.normalize("localhost") == nil)
        #expect(DomainMatcher.normalize("not a domain") == nil)
        #expect(DomainMatcher.normalize("") == nil)
        #expect(DomainMatcher.normalize("a..com") == nil)
    }

    @Test func protectsSystemAndOwnApps() {
        let own = "com.baral.nemo"
        #expect(!BlockedAppPolicy.canBlock("com.baral.nemo", ownBundleIdentifier: own))
        #expect(!BlockedAppPolicy.canBlock("COM.APPLE.FINDER", ownBundleIdentifier: own))
        #expect(!BlockedAppPolicy.canBlock("com.apple.dock", ownBundleIdentifier: own))
        #expect(!BlockedAppPolicy.canBlock("com.apple.loginwindow", ownBundleIdentifier: own))
        #expect(BlockedAppPolicy.canBlock("com.tinyspeck.slackmacgap", ownBundleIdentifier: own))
        #expect(BlockedAppPolicy.enforceable(["com.apple.finder", "com.hnc.Discord"], ownBundleIdentifier: own) == ["com.hnc.Discord"])
    }

    @Test func presetsAreValidDomains() {
        for preset in FocusPresets.websites {
            for domain in preset.domains { #expect(DomainMatcher.normalize(domain) == domain) }
        }
    }
}
