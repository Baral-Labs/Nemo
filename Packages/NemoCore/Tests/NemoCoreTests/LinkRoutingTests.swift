import Foundation
import Testing
@testable import NemoCore

@Suite struct LinkRoutingTests {
    private let mailBundleID = "com.apple.mail"
    private let slackBundleID = "com.tinyspeck.slackmacgap"

    @Test func matchesDomainsAndSubdomains() {
        let rule = LinkRoutingRule(website: "github.com", target: .safari(profile: "Work"))

        #expect(rule.matches(URL(string: "https://github.com")!))
        #expect(rule.matches(URL(string: "https://gist.github.com/vktt")!))
        #expect(!rule.matches(URL(string: "https://notgithub.com")!))
        #expect(!rule.matches(URL(string: "nemo://open")!))
    }

    @Test func acceptsWebsiteURLs() {
        let rule = LinkRoutingRule(website: "https://work.example.com/docs", target: .safari(profile: "Work"))

        #expect(rule.matches(URL(string: "https://work.example.com/inbox")!))
    }

    @Test func subdomainWildcardExcludesRootDomain() {
        let rule = LinkRoutingRule(website: "*.example.com", target: .safari(profile: "Work"))

        #expect(rule.matches(URL(string: "https://docs.example.com")!))
        #expect(!rule.matches(URL(string: "https://example.com")!))
    }

    @Test func emptySourceListMatchesAnyApp() {
        let rule = LinkRoutingRule(website: "example.com", target: .safari(profile: "Work"))
        let url = URL(string: "https://example.com")!

        #expect(rule.matches(url))
        #expect(rule.matches(url, sourceAppBundleID: mailBundleID))
    }

    @Test func sourceAppConditionRequiresListedApp() {
        let rule = LinkRoutingRule(
            website: "example.com",
            target: .safari(profile: "Work"),
            sourceAppBundleIDs: [slackBundleID]
        )
        let url = URL(string: "https://example.com/page")!

        #expect(rule.matches(url, sourceAppBundleID: slackBundleID))
        #expect(rule.matches(url, sourceAppBundleID: "COM.TINYSPECK.SLACKMACGAP"))
        #expect(!rule.matches(url, sourceAppBundleID: mailBundleID))
        #expect(!rule.matches(url))
        #expect(!rule.matches(URL(string: "https://other.example")!, sourceAppBundleID: slackBundleID))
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
        #expect(configuration.rules.count == 2)
        #expect(configuration.rules[0].website == "github.com")
        #expect(configuration.rules[0].target == .safari(profile: "Work"))
        #expect(configuration.rules[0].sourceAppBundleIDs.isEmpty)
        #expect(configuration.rules[0].enabled)
        #expect(configuration.rules[1].target == .safari(profile: nil))
        #expect(!configuration.rules[1].enabled)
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
        let text = String(decoding: data, as: UTF8.self)

        #expect(decoded == configuration)
        #expect(!text.contains("\"defaultProfile\""))
        #expect(text.contains("\"defaultTarget\""))
        #expect(text.contains("\"browserBundleID\""))
    }

    @Test func classifiesInstalledBrowsers() {
        #expect(LinkRoutingBrowsers.kind(forBundleID: "com.apple.Safari") == .safari)
        #expect(LinkRoutingBrowsers.kind(forBundleID: "com.brave.Browser") == .chromium)
        #expect(LinkRoutingBrowsers.kind(forBundleID: "net.imput.helium") == .chromium)
        #expect(LinkRoutingBrowsers.kind(forBundleID: "company.thebrowser.Dia") == .other)
        #expect(LinkRoutingBrowsers.kind(forBundleID: "company.thebrowser.Browser") == .other)
        #expect(LinkRoutingBrowsers.kind(forBundleID: "com.example.Editor") == .other)
    }

    @Test func launchPlanForSafari() {
        let plan = LinkLaunchPlan(target: .safari(profile: "Work"), installedKind: .safari)

        #expect(plan == .safari(profile: "Work"))
        #expect(LinkLaunchPlan(target: .safari(), installedKind: .safari) == .safari(profile: nil))
    }

    @Test func launchPlanForChromiumBrowsers() {
        let brave = LinkRoutingTarget(browserBundleID: "com.brave.Browser", profile: "Profile 2")
        let helium = LinkRoutingTarget(browserBundleID: "net.imput.helium")

        #expect(
            LinkLaunchPlan(target: brave, installedKind: .chromium)
                == .chromium(bundleID: "com.brave.Browser", profileDirectory: "Profile 2")
        )
        #expect(
            LinkLaunchPlan(target: helium, installedKind: .chromium)
                == .chromium(bundleID: "net.imput.helium", profileDirectory: "Default")
        )
    }

    @Test func launchPlanForDiaArcAndUnknownAppsOpensAppWithoutProfile() {
        let dia = LinkRoutingTarget(browserBundleID: "company.thebrowser.Dia", profile: "Work")
        let editor = LinkRoutingTarget(browserBundleID: "com.example.Editor")

        #expect(LinkLaunchPlan(target: dia, installedKind: LinkRoutingBrowsers.kind(forBundleID: dia.browserBundleID))
            == .app(bundleID: "company.thebrowser.Dia"))
        #expect(LinkLaunchPlan(target: editor, installedKind: LinkRoutingBrowsers.kind(forBundleID: editor.browserBundleID))
            == .app(bundleID: "com.example.Editor"))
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
            ChromiumProfileInfo(directory: "Default", displayName: "Personal"),
            ChromiumProfileInfo(directory: "Guest Profile", displayName: "Guest Profile"),
            ChromiumProfileInfo(directory: "Profile 1", displayName: "Work"),
            ChromiumProfileInfo(directory: "Profile 2", displayName: "Profile 2"),
        ])
    }

    @Test func missingOrInvalidLocalStateListsNothing() {
        #expect(ChromiumLocalState.profiles(in: Data("not json".utf8)).isEmpty)
        #expect(ChromiumLocalState.profiles(in: Data("{\"profile\":{}}".utf8)).isEmpty)
        #expect(ChromiumLocalState.profiles(root: URL(fileURLWithPath: "/nonexistent-nemo-\(UUID().uuidString)")).isEmpty)
        #expect(ChromiumLocalState.profiles(for: BrowserDefinition.all.first { $0.id == "safari" }!).isEmpty)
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
        #expect(ChromiumLocalState.profiles(for: chrome, home: home) == [
            ChromiumProfileInfo(directory: "Profile 1", displayName: "Work"),
        ])
    }
}
