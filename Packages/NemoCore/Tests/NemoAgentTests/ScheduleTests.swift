import Foundation
import Testing
@testable import NemoAgent

private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

/// A UTC date; 2025-01-06 is a Monday.
private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
    utc.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}

@Suite("Schedule")
struct ScheduleTests {
    @Test func everyMinute() {
        let next = Schedule(cron: "* * * * *")!.nextRun(after: date(2025, 1, 6, 10, 15), calendar: utc)
        #expect(next == date(2025, 1, 6, 10, 16))
    }

    @Test func nextRunIsStrictlyAfter() {
        let schedule = Schedule(cron: "30 9 * * *")!
        #expect(schedule.nextRun(after: date(2025, 1, 6, 9, 30), calendar: utc) == date(2025, 1, 7, 9, 30))
        #expect(schedule.nextRun(after: date(2025, 1, 6, 9, 29), calendar: utc) == date(2025, 1, 6, 9, 30))
        #expect(schedule.nextRun(after: date(2025, 1, 6, 9, 29).addingTimeInterval(45), calendar: utc) == date(2025, 1, 6, 9, 30))
    }

    @Test func stepsAndRanges() {
        let schedule = Schedule(cron: "*/15 8-9 * * *")!
        #expect(schedule.minutes == [0, 15, 30, 45])
        #expect(schedule.hours == [8, 9])
        #expect(schedule.nextRun(after: date(2025, 1, 6, 9, 45), calendar: utc) == date(2025, 1, 7, 8, 0))
    }

    @Test func weekdaysSkipTheWeekend() {
        let schedule = Schedule(cron: "0 8 * * 1-5")!
        // Friday 2025-01-10 → Monday 2025-01-13.
        #expect(schedule.nextRun(after: date(2025, 1, 10, 8, 0), calendar: utc) == date(2025, 1, 13, 8, 0))
    }

    @Test func namesAndSevenAsSunday() {
        #expect(Schedule(cron: "0 9 * * 7")!.daysOfWeek == [0])
        #expect(Schedule(cron: "0 9 * * mon,fri")!.daysOfWeek == [1, 5])
        #expect(Schedule(cron: "0 9 1 jan,jul *")!.months == [1, 7])
    }

    @Test func dayOfMonthAndWeekAreOred() {
        let schedule = Schedule(cron: "0 9 13 * 5")!
        // Monday the 6th: the next hit is Friday the 10th, before the 13th.
        #expect(schedule.nextRun(after: date(2025, 1, 6), calendar: utc) == date(2025, 1, 10, 9, 0))
        #expect(schedule.nextRun(after: date(2025, 1, 10, 9, 0), calendar: utc) == date(2025, 1, 13, 9, 0))
    }

    @Test func monthEndRollsOver() {
        let schedule = Schedule(cron: "0 0 31 * *")!
        #expect(schedule.nextRun(after: date(2025, 2, 1), calendar: utc) == date(2025, 3, 31))
    }

    @Test func rejectsBadCron() {
        for bad in ["", "* * * *", "60 * * * *", "* 24 * * *", "* * 0 * *", "*/0 * * * *", "5-1 * * * *", "a b c d e", "* * * * * *"] {
            #expect(Schedule(cron: bad) == nil, "\(bad)")
        }
    }

    @Test func daylightSavingGapIsSkippedNotShifted() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        // 02:30 doesn't exist on 2025-03-09 in New York.
        let start = calendar.date(from: DateComponents(year: 2025, month: 3, day: 8, hour: 12))!
        let next = Schedule(cron: "30 2 * * *")!.nextRun(after: start, calendar: calendar)!
        let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: next)
        #expect(parts.day == 10 && parts.hour == 2 && parts.minute == 30)
    }

    @Test(arguments: [
        ("every minute", "* * * * *"),
        ("every 15 minutes", "*/15 * * * *"),
        ("hourly", "0 * * * *"),
        ("every hour", "0 * * * *"),
        ("every 2 hours", "0 */2 * * *"),
        ("daily at 9:30", "30 9 * * *"),
        ("every day at 8am", "0 8 * * *"),
        ("every day at 8:30 pm", "30 20 * * *"),
        ("at 6pm", "0 18 * * *"),
        ("every weekday at 8am", "0 8 * * 1,2,3,4,5"),
        ("weekdays at 17:45", "45 17 * * 1,2,3,4,5"),
        ("weekends at noon", "0 12 * * 0,6"),
        ("every monday at 9am", "0 9 * * 1"),
        ("every Monday and Friday at 9am", "0 9 * * 1,5"),
        ("weekly on monday at 9", "0 9 * * 1"),
        ("monthly on the 1st at 9am", "0 9 1 * *"),
        ("every 15th at midnight", "0 0 15 * *"),
        ("every day at 12am", "0 0 * * *"),
        ("every day at 12pm", "0 12 * * *"),
    ])
    func plainEnglish(phrase: String, cron: String) {
        let parsed = Schedule(phrase)
        let expected = Schedule(cron: cron)
        #expect(parsed != nil, "\(phrase)")
        #expect(parsed == expected, "\(phrase)")
    }

    @Test(arguments: ["", "whenever", "every banana", "every weekday", "every day at 25:00", "at 13pm", "every 0 minutes", "every 90 minutes"])
    func rejectsNonsense(phrase: String) {
        #expect(Schedule(phrase) == nil, "\(phrase)")
    }
}
