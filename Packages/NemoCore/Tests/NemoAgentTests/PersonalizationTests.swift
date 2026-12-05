import Foundation
import Testing
@testable import NemoAgent

@Suite struct PersonalizationTests {
    @Test func contactCardFactsMarkPrivateDetails() {
        var card = MeCard()
        card.givenName = "Vikrant"
        card.familyName = "Baral"
        card.jobTitle = "Engineer"
        card.organization = "Baral Labs"
        card.phones = [.init(label: "_$!<Mobile>!$_", value: "+91 99999 00000")]
        card.emails = [.init(label: "_$!<Home>!$_", value: "v@example.com")]
        card.relations = [.init(label: "_$!<Spouse>!$_", value: "Sam")]
        card.birthday = DateComponents(month: 3, day: 14)
        let facts = PersonalFacts.contactCard(card) { "\($0.day!)/\($0.month!)" }
        #expect(facts.map(\.text) == [
            "My name is Vikrant Baral", "I work as an Engineer at Baral Labs", "My spouse's name is Sam",
            "My mobile phone number is +91 99999 00000", "My home email address is v@example.com", "My birthday is 14/3",
        ])
        #expect(facts.filter(\.isSensitive).count == 3)
    }

    @Test func workingHoursComeFromWeekdayEvents() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let monday = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 2)))
        var events: [PersonalFacts.EventTime] = []
        for day in 0..<5 {
            let base = monday.addingTimeInterval(Double(day) * 86_400)
            events.append(.init(start: base.addingTimeInterval(9 * 3600), end: base.addingTimeInterval(10 * 3600)))
            events.append(.init(start: base.addingTimeInterval(16 * 3600), end: base.addingTimeInterval(17.5 * 3600)))
        }
        // A weekend event doesn't count.
        events.append(.init(start: monday.addingTimeInterval(5 * 86_400 + 3600), end: monday.addingTimeInterval(5 * 86_400 + 7200)))
        let facts = PersonalFacts.calendar(events: events, accounts: ["me@gmail.com", "me@contoso.com"], calendar: calendar)
        #expect(facts.map(\.text) == ["My workday usually runs from 09:00 to 17:30", "My work email domain is contoso.com"])
        #expect(PersonalFacts.calendar(events: Array(events.prefix(4)), accounts: [], calendar: calendar).isEmpty)
    }

    @Test func appsLocationAndDeveloperFacts() {
        let apps = PersonalFacts.apps(installed: ["Xcode", "Figma", "Safari", "Obsidian"], browser: "Arc", mail: "Mail")
        #expect(apps.map(\.text) == [
            "I develop software (I use Xcode)", "I do design work (I use Figma)", "I take notes in Obsidian",
            "My web browser is Arc", "I use Mail for email",
        ])
        #expect(PersonalFacts.location(city: "Pune", region: "Maharashtra", country: "India").first?.text
            == "I'm based in Pune, Maharashtra, India")
        #expect(PersonalFacts.location(city: nil, region: "Maharashtra", country: "India").isEmpty)

        let git = """
        [core]
            editor = vim
        [user]
            name = Vikrant Baral
            email = "v@example.com"
        """
        let hosts = """
        github.com:
            git_protocol: https
            user: vktt
        """
        let developer = PersonalFacts.developer(gitConfig: git, ghHosts: hosts)
        #expect(developer.map(\.text) == ["I commit to Git as Vikrant Baral <v@example.com>", "My GitHub username is vktt"])
        #expect(developer.first?.isSensitive == true)
        #expect(PersonalFacts.developer(gitConfig: nil, ghHosts: "ghe.example.com:\n    user: x").isEmpty)
    }

    @Test func liveContextDescribesConventions() throws {
        let context = PersonalContext(locale: Locale(identifier: "en_GB"), timeZone: try #require(TimeZone(identifier: "Europe/London")),
                                      device: "MacBook Pro", systemVersion: "macOS 26.1")
        let section = context.promptSection
        #expect(section.contains("Units: metric") && section.contains("Europe/London") && section.contains("GBP"))
        #expect(section.contains("Device: MacBook Pro, macOS 26.1"))
        #expect(PersonalContext.adding(nil, to: "Base") == "Base")
        #expect(PersonalContext.adding(context, to: nil) == section)
    }

    @Test func clockRoundsToQuarterHours() {
        #expect(PersonalFacts.clock(9 * 60 + 8) == "09:15")
        #expect(PersonalFacts.clock(24 * 60) == "23:45")
    }
}
