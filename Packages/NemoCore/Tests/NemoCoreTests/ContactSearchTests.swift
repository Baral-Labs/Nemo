import Testing
@testable import NemoCore

@Suite struct ContactSearchTests {
    let ada = ContactCandidate(id: "1", givenName: "Ada", familyName: "Lovelace", organization: "Analytical Engines",
                               emails: [LabeledValue("ada@example.com", label: "work")],
                               phones: [LabeledValue("+44 20 7946 0958", label: "mobile")])
    let adam = ContactCandidate(id: "2", givenName: "Adam", familyName: "Smith", nickname: "Smitty")
    let bob = ContactCandidate(id: "3", givenName: "Bob", familyName: "Adair")
    let zoe = ContactCandidate(id: "4", givenName: "Zoë", familyName: "Ünal")
    let acme = ContactCandidate(id: "5", organization: "Acme Corp", emails: [LabeledValue("hello@acme.com")])
    var all: [ContactCandidate] { [bob, adam, zoe, ada, acme] }

    private func ids(_ query: String) -> [String] { ContactSearch.rank(all, query: query).map(\.id) }

    @Test func emptyQueryListsAlphabetically() {
        #expect(ids("") == ["5", "1", "2", "3", "4"])
    }

    @Test func namesWithoutLeadingLetterSortLast() {
        let phoneOnly = ContactCandidate(id: "p", phones: [LabeledValue("+886 939")])
        let ranked = ContactSearch.rank([phoneOnly, zoe, ada], query: "").map(\.id)
        #expect(ranked == ["1", "4", "p"])
    }

    @Test func ranksExactThenPrefixThenWordPrefix() {
        // "Ada Lovelace" (prefix) before "Adam Smith" (prefix), before "Bob Adair" (word prefix).
        #expect(ids("ada") == ["1", "2", "3"])
        #expect(ids("ada lovelace") == ["1"])
        #expect(ids("lovelace ada") == ["1"])
    }

    @Test func matchesNicknameOrganizationAndEmail() {
        #expect(ids("smitty") == ["2"])
        #expect(ids("analytical") == ["1"])
        #expect(ids("acme") == ["5"])
        #expect(ids("hello@") == ["5"])
    }

    @Test func ignoresCaseAndDiacritics() {
        #expect(ids("zoe unal") == ["4"])
        #expect(ids("ZOË") == ["4"])
    }

    @Test func matchesPhoneDigitsIgnoringFormatting() {
        #expect(ids("7946") == ["1"])
        #expect(ids("020 7946") == [])
        #expect(ids("20-7946") == ["1"])
        #expect(ids("09") == [])
    }

    @Test func displayNameFallsBack() {
        #expect(acme.displayName == "Acme Corp")
        #expect(ContactCandidate(id: "x", phones: [LabeledValue("555")]).displayName == "555")
        #expect(ContactCandidate(id: "y").displayName == "No Name")
        #expect(ContactCandidate(id: "z", givenName: "Ada", displayName: "Lady Ada").displayName == "Lady Ada")
    }

    @Test func initialsAndSubtitle() {
        #expect(ada.initials == "AL")
        #expect(acme.initials == "AC")
        #expect(ada.subtitle == "Analytical Engines · ada@example.com")
        #expect(acme.subtitle == "hello@acme.com")
        #expect(bob.subtitle == nil)
    }

    @Test func searchItemOpensContactsApp() {
        let item = ada.searchItem
        #expect(item.stableKey == "contact:1")
        #expect(item.subtype == .contact)
        #expect(item.target == .url("addressbook://1"))
    }

    @Test func links() {
        #expect(ContactLinks.dialable(" +1 (555) 010-9999 ") == "+15550109999")
        #expect(ContactLinks.call("(555) 010") == "tel:555010")
        #expect(ContactLinks.message("+1 555") == "sms:+1555")
        #expect(ContactLinks.email("a.b+c@example.com") == "mailto:a.b+c@example.com")
        #expect(ContactLinks.faceTime("ada@example.com") == "facetime:ada@example.com")
        #expect(ContactLinks.faceTime("+1 555", audio: true) == "facetime-audio:+1555")
    }

    @Test func roleCombinesPositionAndOrganization() {
        let c = ContactCandidate(id: "r", givenName: "Ada", organization: "Acme", jobTitle: "CTO", department: "R&D")
        #expect(c.role == "CTO, R&D · Acme")
        #expect(acme.role == nil)
        #expect(ada.role == "Analytical Engines")
        #expect(bob.role == nil)
    }

    @Test func mapAndWebLinks() {
        #expect(ContactLinks.map("1 Infinite Loop\nCupertino CA") == "maps://?q=1%20Infinite%20Loop,%20Cupertino%20CA")
        #expect(ContactLinks.web("example.com") == "https://example.com")
        #expect(ContactLinks.web("http://x.org") == "http://x.org")
    }
}
