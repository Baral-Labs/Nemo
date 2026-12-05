import Foundation
import NemoAI
import Testing
@testable import NemoAgent

struct ToolDateTests {
    let utc = TimeZone(identifier: "UTC")!

    @Test func parsesBareDay() throws {
        let parsed = try #require(ToolDate.parse("2025-03-01", timeZone: utc))
        #expect(!parsed.hasTime)
        #expect(parsed.date == Date(timeIntervalSince1970: 1_740_787_200))
    }

    @Test func parsesLocalTimes() throws {
        let minutes = try #require(ToolDate.parse("2025-03-01T14:30", timeZone: utc))
        #expect(minutes.hasTime)
        #expect(minutes.date == Date(timeIntervalSince1970: 1_740_787_200 + 14 * 3600 + 30 * 60))
        let spaced = try #require(ToolDate.parse("2025-03-01 14:30:15", timeZone: utc))
        #expect(spaced.date == minutes.date.addingTimeInterval(15))
    }

    @Test func parsesOffsets() throws {
        let parsed = try #require(ToolDate.parse("2025-03-01T14:30:00+02:00"))
        #expect(parsed.date == Date(timeIntervalSince1970: 1_740_787_200 + 12 * 3600 + 30 * 60))
        #expect(ToolDate.parse("2025-03-01T12:30:00.500Z") != nil)
    }

    @Test func rejectsGarbage() {
        #expect(ToolDate.parse("tomorrow") == nil)
        #expect(ToolDate.parse("") == nil)
        let args: JSONValue = ["due": "next week"]
        #expect(throws: ToolError.self) { try ToolDate.optional(args, "due") }
        #expect(try! ToolDate.optional(["x": "1"], "due") == nil)
    }

    @Test func formatsWithOffset() {
        let text = ToolDate.format(Date(timeIntervalSince1970: 1_740_787_200), timeZone: utc)
        #expect(text == "2025-03-01T00:00+00:00 (Sat)")
        #expect(ToolDate.format(Date(timeIntervalSince1970: 1_740_787_200), timeZone: utc, includeTime: false) == "2025-03-01 (Sat)")
    }
}
