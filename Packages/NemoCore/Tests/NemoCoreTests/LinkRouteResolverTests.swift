import Foundation
import Testing
@testable import NemoCore

@MainActor
private final class FakeLinkLauncher: LinkBrowserLaunching {
    enum Call: Equatable {
        case chromium(URL, [String])
        case app(URL, URL)
        case safari(URL, profile: String, defaultProfile: String, url: URL)
    }

    let installed: Set<String>
    var lookups: [String] = []
    var calls: [Call] = []

    init(_ installed: Set<String>) {
        self.installed = installed
    }

    func applicationURL(for bundleID: String) -> URL? {
        lookups.append(bundleID)
        return installed.contains(bundleID) ? appURL(bundleID) : nil
    }

    func openChromium(at application: URL, arguments: [String]) async throws {
        calls.append(.chromium(application, arguments))
    }

    func openApp(at application: URL, url: URL) async throws {
        calls.append(.app(application, url))
    }

    func openSafari(at application: URL, profile: String, defaultProfile: String, url: URL) async throws {
        calls.append(.safari(application, profile: profile, defaultProfile: defaultProfile, url: url))
    }
}

private func appURL(_ bundleID: String) -> URL {
    URL(filePath: "/Applications/\(bundleID).app", directoryHint: .isDirectory)
}

@MainActor
@Suite struct LinkRouteResolverTests {
    private let safari = LinkRoutingBrowser.safariBundleID
    private let chrome = "com.google.Chrome"
    private let brave = "com.brave.Browser"
    private let slack = "com.tinyspeck.slackmacgap"
    private let nemo = "com.baral-labs.nemo"
    private let url = URL(string: "https://github.com/a%20b?x=1&y=2#section")!

    private func resolve(
        _ launcher: FakeLinkLauncher,
        enabled: Bool = true,
        defaultTarget: LinkRoutingTarget = .safari(profile: "Personal"),
        rules: [LinkRoutingRule] = [],
        source: String? = nil
    ) throws -> LinkRoute {
        let config = LinkRoutingConfiguration(enabled: enabled, defaultTarget: defaultTarget, rules: rules)
        return try config.resolve(url, sourceAppBundleID: source, selfBundleID: nemo, launcher: launcher)
    }

    @Test func sourceRuleSelectsChromiumAndLaunchesExactlyOnce() async throws {
        let launcher = FakeLinkLauncher([chrome, safari])
        let rule = LinkRoutingRule(website: "github.com", target: .init(browserBundleID: chrome, profile: "Profile 1"),
                                   sourceAppBundleIDs: [slack])
        let route = try resolve(launcher, rules: [rule], source: slack)
        #expect(route.browserName == "Google Chrome")
        #expect(route.fallbackNotice == nil)
        #expect(launcher.calls.isEmpty)
        try await route.open(url, with: launcher)
        #expect(launcher.lookups == [chrome])
        #expect(launcher.calls == [.chromium(appURL(chrome), ["--profile-directory=Profile 1", url.absoluteString])])

        let unknown = try resolve(launcher, rules: [rule])
        #expect(unknown.target == .safari(profile: "Personal"))
    }

    @Test func missingRuleBrowserUsesConfiguredSafariDefault() async throws {
        let launcher = FakeLinkLauncher([safari])
        let rule = LinkRoutingRule(website: "github.com", target: .init(browserBundleID: brave))
        let route = try resolve(launcher, defaultTarget: .safari(profile: "Home"), rules: [rule])
        #expect(route.fallbackNotice == "Brave isn't installed. Nemo opened the link in Safari instead.")
        try await route.open(url, with: launcher)
        #expect(launcher.calls == [.safari(appURL(safari), profile: "Home", defaultProfile: "Home", url: url)])
    }

    @Test func safariRuleDoesNotInheritChromiumDirectory() async throws {
        let launcher = FakeLinkLauncher([safari, chrome])
        let rule = LinkRoutingRule(website: "github.com", target: .safari(profile: "Work"))
        let route = try resolve(launcher, defaultTarget: .init(browserBundleID: chrome, profile: "Profile 2"), rules: [rule])
        try await route.open(url, with: launcher)
        #expect(launcher.calls == [.safari(appURL(safari), profile: "Work", defaultProfile: "Personal", url: url)])
    }

    @Test func missingDefaultFallsBackToPlainSafariAndReportsFirstProblem() async throws {
        let launcher = FakeLinkLauncher([safari])
        let rule = LinkRoutingRule(website: "github.com", target: .init(browserBundleID: brave))
        let route = try resolve(launcher, defaultTarget: .init(browserBundleID: chrome), rules: [rule])
        #expect(route.fallbackNotice == "Brave isn't installed. Nemo opened the link in Safari instead.")
        try await route.open(url, with: launcher)
        #expect(launcher.lookups == [brave, chrome, safari])
        #expect(launcher.calls == [.app(appURL(safari), url)])
    }

    @Test func neverRoutesBackToNemo() throws {
        let launcher = FakeLinkLauncher([safari, nemo])
        let rule = LinkRoutingRule(website: "github.com", target: .init(browserBundleID: nemo.uppercased()))
        let route = try resolve(launcher, defaultTarget: .init(browserBundleID: nemo), rules: [rule])
        #expect(launcher.lookups == [safari])
        #expect(route.fallbackNotice == "Links can't be opened in Nemo itself. Nemo opened the link in Safari instead.")
    }

    @Test func missingBrowserIsCheckedOnlyOnce() {
        let launcher = FakeLinkLauncher([])
        #expect(throws: LinkRouteError.noBrowserAvailable) { try resolve(launcher) }
        #expect(launcher.lookups == [safari])
        #expect(launcher.calls.isEmpty)
    }

    @Test func routingOffBypassesRulesAndSafariAutomation() async throws {
        let launcher = FakeLinkLauncher([safari, chrome])
        let rule = LinkRoutingRule(website: "github.com", target: .init(browserBundleID: chrome))
        let route = try resolve(launcher, enabled: false, rules: [rule])
        #expect(route.fallbackNotice == nil)
        try await route.open(url, with: launcher)
        #expect(launcher.lookups == [safari])
        #expect(launcher.calls == [.app(appURL(safari), url)])
    }

    @Test(arguments: ["company.thebrowser.Browser", "company.thebrowser.dia", "com.example.Editor"])
    func appsReceiveOnlyTheLink(_ bundleID: String) async throws {
        let launcher = FakeLinkLauncher([bundleID])
        let route = try resolve(launcher, defaultTarget: .init(browserBundleID: bundleID, profile: "Ignored"))
        try await route.open(url, with: launcher)
        #expect(launcher.calls == [.app(appURL(bundleID), url)])
    }

    @Test(arguments: ["com.google.Chrome", "com.brave.Browser", "net.imput.helium", "com.microsoft.edgemac", "com.vivaldi.Vivaldi", "org.chromium.Chromium"])
    func chromiumUsesDefaultDirectoryWhenUnspecified(_ bundleID: String) async throws {
        let launcher = FakeLinkLauncher([bundleID])
        let route = try resolve(launcher, defaultTarget: .init(browserBundleID: bundleID))
        try await route.open(url, with: launcher)
        #expect(launcher.calls == [.chromium(appURL(bundleID), ["--profile-directory=Default", url.absoluteString])])
    }
}
