import Foundation
import Testing
@testable import NemoCore

@Suite struct NextMeetingTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }
    func date(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2025, month: 10, day: 6, hour: hour, minute: minute))!
    }
    var now: Date { date(9) }

    func event(_ title: String, _ start: Date, minutes: Int = 30, allDay: Bool = false, declined: Bool = false,
               cancelled: Bool = false, location: String = "", notes: String = "") -> EventCandidate {
        EventCandidate(id: title, title: title, start: start, end: start.addingTimeInterval(Double(minutes) * 60),
                       isAllDay: allDay, location: location, notes: notes, isDeclined: declined, isCancelled: cancelled)
    }

    func select(_ events: [EventCandidate], _ options: NextMeetingOptions = .init()) -> NextMeeting? {
        NextMeetingSelector.select(from: events, now: now, options: options, calendar: calendar)
    }

    @Test func picksTheEarliestUpcomingWithinTheWindow() {
        let meeting = select([event("Later", date(9, 50)), event("Soon", date(9, 20)), event("Far", date(12))])
        #expect(meeting?.event.title == "Soon")
        #expect(meeting?.isInProgress == false)
        #expect(select([event("Far", date(12))]) == nil)
    }

    @Test func skipsAllDayDeclinedAndCancelled() {
        let events = [event("Holiday", date(9, 10), allDay: true), event("No", date(9, 5), declined: true),
                      event("Gone", date(9, 6), cancelled: true), event("Yes", date(9, 30))]
        #expect(select(events)?.event.title == "Yes")
    }

    @Test func inProgressWinsAndEndedMeetingsAreIgnored() {
        let events = [event("Over", date(8), minutes: 30), event("Now", date(8, 45), minutes: 30), event("Next", date(9, 10))]
        let meeting = select(events)
        #expect(meeting?.event.title == "Now")
        #expect(meeting?.isInProgress == true)
    }

    @Test func onlyMeetingsWithLinksWhenAsked() {
        let events = [event("Lunch", date(9, 10)),
                      event("Call", date(9, 20), location: "https://zoom.us/j/123456789"),
                      event("Huddle", date(9, 30), notes: "Join https://app.slack.com/huddle/T123/C456")]
        #expect(select(events, .init(onlyWithLinks: true))?.event.title == "Call")
        #expect(select([events[0]], .init(onlyWithLinks: true)) == nil)
        #expect(events[2].meetingLink != nil)
    }

    @Test func alwaysShowTodayIgnoresTheWindowButNotTomorrow() {
        let options = NextMeetingOptions(alwaysShowToday: true)
        #expect(select([event("Afternoon", date(15))], options)?.event.title == "Afternoon")
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: date(15))!
        #expect(select([event("Tomorrow", tomorrow)], options) == nil)
    }

    @Test func windowIsConfigurable() {
        #expect(select([event("Soon", date(9, 20))], .init(windowMinutes: 10)) == nil)
        #expect(select([event("Soon", date(9, 20))], .init(windowMinutes: 30)) != nil)
    }

    @Test func formatsCountdowns() {
        #expect(MeetingStatusText.countdown(12 * 60) == "12m")
        #expect(MeetingStatusText.countdown(12 * 60 + 1) == "13m")
        #expect(MeetingStatusText.countdown(30) == "<1m")
        #expect(MeetingStatusText.countdown(3600) == "1h")
        #expect(MeetingStatusText.countdown(65 * 60) == "1h 5m")
    }

    @Test func formatsStatusText() {
        let soon = NextMeeting(event: event("Standup", date(9, 12)), isInProgress: false)
        #expect(MeetingStatusText.text(for: soon, now: now) == "Standup · 12m")
        let current = NextMeeting(event: event("Standup", date(8, 50)), isInProgress: true)
        #expect(MeetingStatusText.text(for: current, now: now) == "now · Standup")
    }

    @Test func statusTextNeverExceedsTheLimit() {
        let long = "Quarterly planning and roadmap review with everyone"
        for (start, progress) in [(date(10, 59), false), (date(8, 30), true)] {
            let meeting = NextMeeting(event: event(long, start), isInProgress: progress)
            for limit in [4, 16, 40] {
                #expect(MeetingStatusText.text(for: meeting, now: now, titleLimit: limit).count <= MeetingStatusText.maximumLength)
            }
        }
        #expect(MeetingStatusText.shorten("Quarterly planning", to: 8) == "Quarter…")
    }

    @Test func detectsSlackHuddlesOnlyForHuddleLinks() {
        #expect(MeetingLink.find(in: ["https://app.slack.com/huddle/T1/C2"]) != nil)
        #expect(MeetingLink.find(in: ["https://acme.slack.com/huddle/T1/C2"]) != nil)
        #expect(MeetingLink.find(in: ["https://app.slack.com/client/T1/C2"]) == nil)
        #expect(MeetingLink.find(in: ["https://slack.com/pricing"]) == nil)
        #expect(MeetingLink.serviceName(URL(string: "https://app.slack.com/huddle/T1/C2")!) == "Slack Huddle")
    }
}

@Suite struct StatusDisplayTests {
    @Test func defaultsToTheIcon() {
        let display = StatusDisplay.compose(StatusInputs())
        #expect(display.text == nil)
        #expect(display.symbolName == StatusDisplay.defaultSymbol)
        #expect(!display.needsTicker)
    }

    @Test func timerBeatsFocusBeatsMeeting() {
        var inputs = StatusInputs(timerRemaining: 272, focusRemaining: 900, meetingText: "Standup · 12m")
        #expect(StatusDisplay.compose(inputs).text == "4:32")
        #expect(StatusDisplay.compose(inputs).symbolName == "timer")
        inputs.timerRemaining = nil
        #expect(StatusDisplay.compose(inputs).text == "Focus 15:00")
        inputs.focusRemaining = nil
        let meeting = StatusDisplay.compose(inputs)
        #expect(meeting.text == "Standup · 12m")
        // Minute countdowns are refreshed on the minute, not by the 1 Hz ticker.
        #expect(!meeting.needsTicker)
    }

    @Test func inProgressMeetingNeedsNoTicker() {
        let display = StatusDisplay.compose(StatusInputs(meetingText: "now · Standup"))
        #expect(!display.needsTicker)
    }

    @Test func timerLabelsAndExtrasStayCompact() {
        let display = StatusDisplay.compose(StatusInputs(timerRemaining: 3723, timerLabel: "Deep work session", otherTimers: 2))
        #expect(display.text?.contains("1:02:03 +2") == true)
        #expect((display.text?.count ?? 0) <= MeetingStatusText.maximumLength)
        #expect(StatusDisplay.compose(StatusInputs(timerRemaining: 60, timerLabel: "tea")).text == "tea 1:00")
    }
}
