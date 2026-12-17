import Foundation
import Testing
@testable import NemoCore

@MainActor
final class FakeLinkLauncher: LinkBrowserLaunching {
    enum Call: Equatable {
        case chromium(bundleID: String, arguments: [String])
        case app(bundleID: String, url: URL)
        case safari(profile: String?, url: URL)
    }

    let installed: Set<String>
    private(set) var calls: [Call] = []

    init(installed: Set<String>) {
        self.installed = installed
    }

    func isInstalled(bundleID: String) -> Bool {
        installed.contains(bundleID)
    }

    func openChromium(bundleID: String, arguments: [String]) async throws {
        calls.append(.chromium(bundleID: bundleID, arguments: arguments))
    }

    func openApp(bundleID: String, url: URL) async throws {
        calls.append(.app(bundleID: bundleID, url: url))
    }

    func openSafari(profile: String?, url: URL) async throws {
        calls.append(.safari(profile: profile, url: url))
    }
}

@MainActor
@Suite struct LinkRouteResolverTests {
    private let safari = LinkRoutingBrowsers.safariBundleID
    private let chrome = "com.google.Chrome"
    private let brave = "com.brave.Browser"
    private let arc = "company.thebrowser.Browser"
    private let slack = "com.tinyspeck.slackmacgap"
    private let nemo = "com.baral-labs.nemo"
    private let url = URL(string: "https://github.com/vktt/nemo")!

    private func resolve(
        installed: Set<String>,
        configuration: LinkRoutingConfiguration,
        source: String? = nil
    ) throws -> LinkRoute {
        try LinkRouteResolver.resolve(
            url,
            sourceAppBundleID: source,
            configuration: configuration,
            selfBundleID: nemo,
            launcher: FakeLinkLauncher(installed: installed)
        )
    }

    private func config(
        defaultTarget: LinkRoutingTarget = .safari(profile: "Personal"),
        rules: [LinkRoutingRule] = []
    ) -> LinkRoutingConfiguration {
        LinkRoutingConfiguration(enabled: true, defaultTarget: defaultTarget, rules: rules)
    }

    @Test func ruleTargetWinsWhenInstalled() throws {
        let rule = LinkRoutingRule(website: "github.com", target: LinkRoutingTarget(browserBundleID: chrome, profile: "Profile 1"))
        let route = try resolve(installed: [safari, chrome], configuration: config(rules: [rule]))

        #expect(route.plan == .chromium(bundleID: chrome, profileDirectory: "Profile 1"))
        #expect(route.browserName == "Google Chrome")
        #expect(route.fallbackNotice == nil)
    }

    @Test func missingRuleBrowserFallsBackToDefaultTarget() throws {
        let rule = LinkRoutingRule(website: "github.com", target: LinkRoutingTarget(browserBundleID: brave, profile: "Work"))
        let route = try resolve(installed: [safari], configuration: config(rules: [rule]))

        #expect(route.plan == .safari(profile: "Personal"))
        #expect(route.fallbackNotice == "Brave isn't installed. Nemo opened the link in Safari instead.")
    }

    @Test func missingDefaultFallsBackToSafari() throws {
        let rule = LinkRoutingRule(website: "github.com", target: LinkRoutingTarget(browserBundleID: brave, profile: "Work"))
        let route = try resolve(
            installed: [safari],
            configuration: config(defaultTarget: LinkRoutingTarget(browserBundleID: chrome, profile: "Default"), rules: [rule])
        )

        #expect(route.plan == .safari(profile: nil))
        #expect(route.browserName == "Safari")
        #expect(route.fallbackNotice == "Brave isn't installed. Nemo opened the link in Safari instead.")
    }

    @Test func routesNeverGoBackToNemo() throws {
        let rule = LinkRoutingRule(website: "github.com", target: LinkRoutingTarget(browserBundleID: nemo))
        let route = try resolve(installed: [safari, nemo], configuration: config(rules: [rule]))

        #expect(route.plan == .safari(profile: "Personal"))
        #expect(route.fallbackNotice == "Links can't be opened in Nemo itself. Nemo opened the link in Safari instead.")
    }

    @Test func throwsWhenNoBrowserCanOpenTheLink() {
        #expect(throws: LinkRouteError.noBrowserAvailable) {
            try resolve(installed: [], configuration: config())
        }
    }

    @Test func routingOffSendsEveryLinkToSafariWithoutProfile() throws {
        let rule = LinkRoutingRule(website: "github.com", target: LinkRoutingTarget(browserBundleID: chrome, profile: "Default"))
        var configuration = config(rules: [rule])
        configuration.enabled = false
        let route = try resolve(installed: [safari, chrome], configuration: configuration)

        #expect(route.plan == .safari(profile: nil))
        #expect(route.fallbackNotice == nil)
    }

    @Test func sourceAppRuleOnlyMatchesItsSender() throws {
        let rule = LinkRoutingRule(
            website: "github.com",
            target: LinkRoutingTarget(browserBundleID: chrome, profile: "Default"),
            sourceAppBundleIDs: [slack]
        )
        let configuration = config(rules: [rule])

        let unknown = try resolve(installed: [safari, chrome], configuration: configuration)
        #expect(unknown.plan == .safari(profile: "Personal"))

        let fromSlack = try resolve(installed: [safari, chrome], configuration: configuration, source: slack)
        #expect(fromSlack.plan == .chromium(bundleID: chrome, profileDirectory: "Default"))
    }

    @Test func profileOnlyAppsOpenWithoutProfileArguments() throws {
        let rule = LinkRoutingRule(website: "github.com", target: LinkRoutingTarget(browserBundleID: arc, profile: "Ignored"))
        let route = try resolve(installed: [safari, arc], configuration: config(rules: [rule]))

        #expect(route.plan == .app(bundleID: arc))
    }

    @Test func chromiumLaunchUsesProfileDirectoryArgumentsAndNoAppOpen() async throws {
        let launcher = FakeLinkLauncher(installed: [chrome])
        let route = LinkRoute(plan: .chromium(bundleID: chrome, profileDirectory: "Profile 1"), browserName: "Google Chrome")

        try await route.open(url, with: launcher)

        #expect(launcher.calls == [.chromium(bundleID: chrome, arguments: ["--profile-directory=Profile 1", "https://github.com/vktt/nemo"])])
    }

    @Test func chromiumDirectoryDefaultsToDefault() throws {
        let route = try resolve(installed: [chrome], configuration: config(defaultTarget: LinkRoutingTarget(browserBundleID: chrome)))

        #expect(route.plan == .chromium(bundleID: chrome, profileDirectory: "Default"))
    }

    @Test func appLaunchHandsTheLinkToTheApp() async throws {
        let launcher = FakeLinkLauncher(installed: [arc])
        let route = LinkRoute(plan: .app(bundleID: arc), browserName: "Arc")

        try await route.open(url, with: launcher)

        #expect(launcher.calls == [.app(bundleID: arc, url: url)])
    }

    @Test func safariLaunchPassesTheProfile() async throws {
        let launcher = FakeLinkLauncher(installed: [safari])
        let route = LinkRoute(plan: .safari(profile: "Work"), browserName: "Safari")

        try await route.open(url, with: launcher)

        #expect(launcher.calls == [.safari(profile: "Work", url: url)])
    }

    @Test func chromiumArgumentsKeepSpacesInProfileDirectories() {
        #expect(LinkRoute.chromiumArguments(profileDirectory: "Profile 2", url: url) == ["--profile-directory=Profile 2", "https://github.com/vktt/nemo"])
    }
}
