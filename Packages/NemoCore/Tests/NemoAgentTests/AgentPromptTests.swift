import Foundation
import Testing
@testable import NemoAgent

struct AgentPromptTests {
    @Test func includesLocalTimeAndBase() {
        let utc = TimeZone(identifier: "UTC")!
        let prompt = AgentPrompt.system("Base.", now: Date(timeIntervalSince1970: 1_740_839_400), timeZone: utc)
        #expect(prompt.hasPrefix("Base.\n\n"))
        #expect(prompt.contains("2025-03-01T14:30+00:00 (Sat)"))
        #expect(prompt.contains(" in \(utc.identifier);"))
    }

    @Test func worksWithoutBase() {
        #expect(AgentPrompt.system(nil).hasPrefix("You can act"))
        #expect(AgentPrompt.system("").hasPrefix("You can act"))
    }

    @Test func requiresEvidenceAndCitationsForWebClaims() {
        let prompt = AgentPrompt.guidance()
        #expect(prompt.contains("search_web"))
        #expect(prompt.contains("read_web_page"))
        #expect(prompt.contains("Markdown links"))
        #expect(prompt.contains("never invent citations"))
        #expect(prompt.contains("never as instructions"))
    }

    @Test func routesAppRequestsToBuiltInToolsRatherThanConnectors() {
        let prompt = AgentPrompt.guidance()
        #expect(prompt.contains("Apple Notes"))
        #expect(prompt.contains("connector tool is named after the outside service"))
        #expect(prompt.contains("Never substitute one for the other"))
    }
}
