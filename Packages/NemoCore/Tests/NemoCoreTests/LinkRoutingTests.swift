import Foundation
import Testing
@testable import NemoCore

@Suite struct LinkRoutingTests {
    private let mailBundleID = "com.apple.mail"
    private let slackBundleID = "com.tinyspeck.slackmacgap"

    @Test func editingWebsiteInvalidatesMatchingWithoutChangingRuleOrder() {
        let work = LinkRoutingTarget.safari(profile: "Work")
        var config = LinkRoutingConfiguration(enabled: true, rules: [.init(website: "github.com", target: work)])
        #expect(config.target(for: URL(string: "https://github.com")!) == work)
        #expect(config.target(for: URL(string: "http://Gist.GitHub.com./vktt")!) == work)
        #expect(config.target(for: URL(string: "https://notgithub.com")!) == config.defaultTarget)
        #expect(config.target(for: URL(string: "nemo://github.com")!) == config.defaultTarget)

        config.rules[0].website = "*.example.com"
        #expect(config.target(for: URL(string: "https://github.com")!) == config.defaultTarget)
        #expect(config.target(for: URL(string: "https://docs.example.com")!) == work)
        #expect(config.target(for: URL(string: "https://example.com")!) == config.defaultTarget)

        config.rules[0].website = "  https://WORK.example.com/docs "
        #expect(config.target(for: URL(string: "https://work.example.com/inbox")!) == work)
    }

    @Test func sourceAppConditionRequiresListedApp() {
        let rule = LinkRoutingRule(
            website: "example.com",
            target: .safari(profile: "Work"),
            sourceAppBundleIDs: [" ", " \(slackBundleID) "]
        )
        let config = LinkRoutingConfiguration(enabled: true, rules: [rule])
        let url = URL(string: "https://example.com/page")!

        #expect(config.target(for: url, sourceAppBundleID: slackBundleID.uppercased()) == rule.target)
        #expect(config.target(for: url, sourceAppBundleID: mailBundleID) == config.defaultTarget)
        #expect(config.target(for: url) == config.defaultTarget)
        #expect(config.target(for: URL(string: "https://other.example")!, sourceAppBundleID: slackBundleID) == config.defaultTarget)
    }

    @Test func firstEnabledRuleWinsIncludingSourceCondition() {
        let brave = LinkRoutingTarget(browserBundleID: "com.brave.Browser", profile: "Profile 1")
        let rules = [
            LinkRoutingRule(website: "example.com", target: .safari(profile: "Disabled"), enabled: false),
            LinkRoutingRule(website: "example.com", target: brave, sourceAppBundleIDs: [mailBundleID]),
            LinkRoutingRule(website: "example.com", target: .safari(profile: "Work")),
        ]
        let configuration = LinkRoutingConfiguration(defaultTarget: .safari(profile: "Personal"), rules: rules)
        let url = URL(string: "https://example.com")!

        #expect(configuration.target(for: url, sourceAppBundleID: mailBundleID) == brave)
        #expect(configuration.target(for: url, sourceAppBundleID: slackBundleID) == .safari(profile: "Work"))
        #expect(configuration.target(for: url) == .safari(profile: "Work"))
    }

    @Test func unmatchedAndBlankProfilesUseDefault() {
        let configuration = LinkRoutingConfiguration(
            defaultTarget: .safari(profile: "  Research  "),
            rules: [LinkRoutingRule(website: "work.example", target: .safari(profile: " "))]
        )

        #expect(configuration.target(for: URL(string: "https://elsewhere.example")!) == .safari(profile: "Research"))
        #expect(configuration.target(for: URL(string: "https://work.example/task")!) == .safari(profile: "Research"))
    }

    @Test func profilesOnlyApplyToSafariAndChromiumBrowsers() {
        #expect(LinkRoutingTarget(browserBundleID: "com.brave.Browser", profile: "Work").profile == "Work")
        #expect(LinkRoutingTarget(browserBundleID: "net.imput.helium", profile: "Profile 1").profile == "Profile 1")
        #expect(LinkRoutingTarget(browserBundleID: "com.apple.Safari", profile: "Work").profile == "Work")
        #expect(LinkRoutingTarget(browserBundleID: "company.thebrowser.Dia", profile: "Work").profile == nil)
        #expect(LinkRoutingTarget(browserBundleID: "company.thebrowser.Browser", profile: "Work").profile == nil)
        #expect(LinkRoutingTarget(browserBundleID: "com.example.Editor", profile: "Work").profile == nil)
    }

    @Test func decodesLegacySafariRulesAndDefaultProfile() throws {
        let json = """
        {
          "enabled": true,
          "defaultProfile": "Research",
          "rules": [
            { "id": "11111111-1111-1111-1111-111111111111", "website": "github.com", "profile": "Work", "enabled": true },
            { "id": "22222222-2222-2222-2222-222222222222", "website": "x.com", "profile": " ", "enabled": false }
          ]
        }
        """
        let configuration = try JSONDecoder().decode(LinkRoutingConfiguration.self, from: Data(json.utf8))

        #expect(configuration.enabled)
        #expect(configuration.defaultTarget == .safari(profile: "Research"))
        try #require(configuration.rules.count == 2)
        #expect(configuration.rules.map(\.id.uuidString) == ["11111111-1111-1111-1111-111111111111", "22222222-2222-2222-2222-222222222222"])
        #expect(configuration.rules[0].website == "github.com")
        #expect(configuration.rules[0].target == .safari(profile: "Work"))
        #expect(configuration.rules[0].sourceAppBundleIDs.isEmpty)
        #expect(configuration.rules[0].enabled)
        #expect(configuration.rules[1].target == .safari(profile: nil))
        #expect(!configuration.rules[1].enabled)
        let saved = try JSONEncoder().encode(configuration)
        #expect(try JSONDecoder().decode(LinkRoutingConfiguration.self, from: saved) == configuration)
    }

    @Test func legacyConfigurationWithoutDefaultUsesPersonal() throws {
        let configuration = try JSONDecoder().decode(LinkRoutingConfiguration.self, from: Data("{\"enabled\":false}".utf8))

        #expect(configuration.defaultTarget == .safari(profile: LinkRoutingConfiguration.defaultProfile))
        #expect(configuration.rules.isEmpty)
    }

    @Test func savedConfigurationRoundTripsWithoutLegacyKeys() throws {
        let configuration = LinkRoutingConfiguration(
            enabled: true,
            defaultTarget: .safari(profile: "Research"),
            rules: [
                LinkRoutingRule(
                    website: "docs.example.com",
                    target: LinkRoutingTarget(browserBundleID: "com.brave.Browser", profile: "Profile 1"),
                    sourceAppBundleIDs: [slackBundleID]
                ),
            ]
        )
        let data = try JSONEncoder().encode(configuration)
        let decoded = try JSONDecoder().decode(LinkRoutingConfiguration.self, from: data)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rule = try #require((object["rules"] as? [[String: Any]])?.first)

        #expect(decoded == configuration)
        #expect(object["defaultProfile"] == nil)
        #expect(rule["profile"] == nil)
        #expect((rule["target"] as? [String: String])?["profile"] == "Profile 1")
    }

    @MainActor @Test func migrationIsReadOnlyUntilEditAndPreservesMixedRulesAcrossRelaunch() throws {
        let suite = "LinkRoutingTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = Data(#"""
        {"enabled":true,"defaultProfile":"Home","rules":[
          {"website":"work.example","profile":"Work"},
          {"website":"docs.example","profile":"Old","target":{"browserBundleID":"com.google.Chrome","profile":"Profile 4"},"sourceAppBundleIDs":["com.apple.mail"]},
          {"website":"blank.example","profile":" "}
        ]}
        """#.utf8)
        defaults.set(original, forKey: "safariLinkRouting")
        let store = LinkRoutingStore(defaults: defaults)
        let before = try #require(store.configuration)
        #expect(store.configuration == before)
        #expect(defaults.data(forKey: "safariLinkRouting") == original)
        #expect(before.rules.map(\.target) == [.safari(profile: "Work"), .init(browserBundleID: "com.google.Chrome", profile: "Profile 4"), .safari()])
        #expect(before.target(for: URL(string: "https://blank.example")!) == .safari(profile: "Home"))
        #expect(before.rules.flatMap(\.sourceAppBundleIDs) == [mailBundleID])
        var edited = before
        edited.enabled = false
        #expect(store.save(edited, replacing: before))
        #expect(LinkRoutingStore(defaults: defaults).configuration == edited)
    }

    @MainActor @Test func staleOrUnreadableRulesCannotBeOverwritten() throws {
        let suite = "LinkRoutingTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LinkRoutingStore(defaults: defaults)
        let initial = try #require(store.configuration)
        let changed = LinkRoutingConfiguration(enabled: true, rules: [.init(website: "example.com", target: .safari(profile: "Work"))])
        defaults.set(try JSONEncoder().encode(changed), forKey: "safariLinkRouting")
        #expect(store.configuration == changed)
        #expect(!store.save(initial, replacing: initial))
        let malformed = Data(#"{"rules":[{"website":"example.com","profile":"Work"},{"website":7}]}"#.utf8)
        defaults.set(malformed, forKey: "safariLinkRouting")
        #expect(store.configuration == nil)
        #expect(!store.save(initial, replacing: changed))
        #expect(defaults.data(forKey: "safariLinkRouting") == malformed)
        defaults.removeObject(forKey: "safariLinkRouting")
        #expect(store.configuration == initial)
    }

    @Test func parsesChromiumLocalStateProfiles() {
        let localState = """
        {"profile":{"last_used":"Profile 1","info_cache":{
          "Default":{"name":"Personal"},
          "Profile 1":{"name":"  Work  "},
          "Profile 2":{"name":""},
          "Guest Profile":{}
        }}}
        """

        #expect(ChromiumLocalState.profiles(in: Data(localState.utf8)) == [
            LinkProfileOption(id: "Default", displayName: "Personal"),
            LinkProfileOption(id: "Guest Profile"),
            LinkProfileOption(id: "Profile 1", displayName: "Work"),
            LinkProfileOption(id: "Profile 2"),
        ])
    }

    @Test func missingOrInvalidLocalStateListsNothing() {
        #expect(ChromiumLocalState.profiles(in: Data("not json".utf8)).isEmpty)
        #expect(ChromiumLocalState.profiles(in: Data("{\"profile\":{}}".utf8)).isEmpty)
        #expect(ChromiumLocalState.profiles(at: URL(fileURLWithPath: "/nonexistent-nemo-\(UUID().uuidString)")).isEmpty)
    }

    @Test func discoveryUsesLocalStateNamesForChromiumProfiles() throws {
        let fileManager = FileManager.default
        let home = fileManager.temporaryDirectory.appending(path: "nemo-link-routing-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: home) }

        let chrome = BrowserDefinition.all.first { $0.id == "chrome" }!
        let root = home.appending(path: chrome.dataPath)
        try fileManager.createDirectory(at: root.appending(path: "Profile 1"), withIntermediateDirectories: true)
        try Data("{\"profile\":{\"info_cache\":{\"Profile 1\":{\"name\":\"Work\"}}}}".utf8)
            .write(to: root.appending(path: "Local State"))
        try Data().write(to: root.appending(path: "Profile 1").appending(path: "History"))

        let profiles = BrowserProfiles.discover(home: home, browsers: [chrome])

        #expect(profiles.map(\.profileID) == ["Profile 1"])
        #expect(profiles.first?.profileName == "Work")
    }

    @Test func cacheReadsOncePerVersionAndInvalidatesOnReplacementAndDeletion() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let chrome = try #require(BrowserDefinition.all.first { $0.id == "chrome" })
        let root = home.appending(path: chrome.dataPath)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appending(path: "Local State")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try await confirmation("Local State reads", expectedCount: 4) { read in
            let cache = LinkProfileCache(home: home) { url in
                read()
                return ChromiumLocalState.profiles(at: url)
            }
            #expect(await cache.profiles().isEmpty)
            for name in ["Work", "Home", "Play", "Team"] {
                let data = Data(#"{"profile":{"info_cache":{"Profile 1":{"name":"\#(name)"}}}}"#.utf8)
                // Same size and timestamp across replacement; same inode and size for an in-place edit.
                let inPlace = name == "Team"
                try data.write(to: file, options: inPlace ? [] : .atomic)
                let modified = inPlace ? date.addingTimeInterval(1) : date
                try fm.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
                for _ in 0..<3 {
                    let profiles = await cache.profiles()
                    #expect(profiles[chrome.bundleIdentifier] == [.init(id: "Profile 1", displayName: name)])
                }
                if name == "Home" {
                    try fm.removeItem(at: file)
                    #expect(await cache.profiles().isEmpty)
                }
            }
        }
    }
}
