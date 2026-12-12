import Foundation
import Testing
@testable import NemoCore

@Suite struct RemoteCapabilityConsentTests {
    private func store() -> UserDefaults {
        let name = "consent-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!; d.removePersistentDomain(forName: name); return d
    }

    @Test func defaultOffAndServerSpecific() {
        let consent = RemoteCapabilityConsent(defaults: store())
        let a = RemoteCapabilityConsent.serverKey(url: "https://Hermes.example.com/", installID: "abc")
        let b = RemoteCapabilityConsent.serverKey(url: "https://other.example.com", installID: "abc")
        let a2 = RemoteCapabilityConsent.serverKey(url: "https://hermes.example.com", installID: "different")
        #expect(!consent.isEnabled(for: a))
        consent.set(true, for: a)
        #expect(consent.isEnabled(for: a))
        #expect(consent.isEnabled(for: RemoteCapabilityConsent.serverKey(url: "https://hermes.example.com", installID: "abc")))
        #expect(!consent.isEnabled(for: b))
        #expect(!consent.isEnabled(for: a2))
        consent.set(false, for: a)
        #expect(!consent.isEnabled(for: a))
    }

    @Test func unconfiguredServerCannotBeEnabled() {
        let consent = RemoteCapabilityConsent(defaults: store())
        let key = RemoteCapabilityConsent.serverKey(url: "", installID: "")
        #expect(key == nil)
        consent.set(true, for: key)
        #expect(!consent.isEnabled(for: key))
    }

    @Test func failureCodesAreVisibleMessages() {
        #expect(RemoteCapabilityStatus.failed("permission_denied").label.contains("can't control"))
        #expect(RemoteCapabilityStatus.failed("weird").label.contains("weird"))
        #expect(RemoteCapabilityStatus.ready.label.hasPrefix("Ready"))
    }
}
