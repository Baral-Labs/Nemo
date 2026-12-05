import Foundation
import Testing
@testable import NemoCore

@Suite struct TimerParserTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }
    func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2025, month: 10, day: day, hour: hour, minute: minute))!
    }
    func parse(_ text: String) -> TimerIntent? { TimerParser.parse(text, now: date(4, 12), calendar: calendar) }

    @Test func parsesCompactDurations() {
        #expect(parse("25m tea") == .timer(seconds: 1500, label: "tea"))
        #expect(parse("1h30m") == .timer(seconds: 5400, label: ""))
        #expect(parse("1h 30m focus work") == .timer(seconds: 5400, label: "focus work"))
        #expect(parse("90s") == .timer(seconds: 90, label: ""))
        #expect(parse("1.5h") == .timer(seconds: 5400, label: ""))
        #expect(parse("2 hours") == .timer(seconds: 7200, label: ""))
    }

    @Test func parsesWordsAndClockStyle() {
        #expect(parse("5 min pasta") == .timer(seconds: 300, label: "pasta"))
        #expect(parse("in 10 minutes") == .timer(seconds: 600, label: ""))
        #expect(parse("1:30") == .timer(seconds: 90, label: ""))
        #expect(parse("1:02:03 bake") == .timer(seconds: 3723, label: "bake"))
        #expect(parse("25") == .timer(seconds: 1500, label: ""))
        #expect(parse("tea 3m") == .timer(seconds: 180, label: "tea"))
        #expect(parse("laundry in 45 min") == .timer(seconds: 2700, label: "laundry"))
    }

    @Test func parsesAbsoluteTimes() {
        #expect(parse("at 15:30") == .timer(seconds: 12600, label: ""))
        #expect(parse("at 3:30pm call") == .timer(seconds: 12600, label: "call"))
        // Already past today: tomorrow.
        #expect(parse("at 9am") == .timer(seconds: 21 * 3600, label: ""))
        #expect(parse("at 15") == nil)
        #expect(parse("at 25:00") == nil)
    }

    @Test func parsesStopwatch() {
        #expect(parse("stopwatch") == .stopwatch)
        #expect(parse(" SW ") == .stopwatch)
    }

    @Test func rejectsNonsense() {
        #expect(parse("") == nil)
        #expect(parse("tea") == nil)
        #expect(parse("0m") == nil)
        #expect(parse("1000h") == nil)
    }

    @Test func formatsDurations() {
        #expect(DurationFormatter.clock(272) == "4:32")
        #expect(DurationFormatter.clock(3723) == "1:02:03")
        #expect(DurationFormatter.clock(0.2) == "0:01")
        #expect(DurationFormatter.clock(-5) == "0:00")
        #expect(DurationFormatter.stopwatch(12.34) == "0:12.3")
        #expect(DurationFormatter.stopwatch(3723.9) == "1:02:03.9")
        #expect(DurationFormatter.spoken(5400) == "1h 30m")
        #expect(DurationFormatter.spoken(90) == "1m 30s")
    }
}

@Suite struct TimerBoardTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func startsAndCountsDownFromAnAbsoluteEnd() throws {
        var board = TimerBoard()
        let timer = board.start(seconds: 600, label: "tea", now: t0)!
        #expect(timer.remaining(at: t0.addingTimeInterval(100)) == 500)
        #expect(board.nextRunning()?.id == timer.id)
        #expect(board.start(seconds: 0, now: t0) == nil)
    }

    @Test func pauseAndResumeKeepRemainingTime() throws {
        var board = TimerBoard()
        let id = board.start(seconds: 600, now: t0)!.id
        board.pause(id, now: t0.addingTimeInterval(100))
        #expect(board.timer(id)?.remaining(at: t0.addingTimeInterval(9999)) == 500)
        #expect(!board.hasCountdown)
        board.resume(id, now: t0.addingTimeInterval(1000))
        #expect(board.timer(id)?.remaining(at: t0.addingTimeInterval(1100)) == 400)
        #expect(board.hasCountdown)
    }

    @Test func addTimeAndRestart() throws {
        var board = TimerBoard()
        let id = board.start(seconds: 60, now: t0)!.id
        board.add(300, to: id, now: t0.addingTimeInterval(10))
        #expect(board.timer(id)?.remaining(at: t0.addingTimeInterval(10)) == 350)
        board.restart(id, now: t0.addingTimeInterval(20))
        #expect(board.timer(id)?.remaining(at: t0.addingTimeInterval(20)) == 360)
    }

    @Test func expiryFinishesOnlyDueTimers() throws {
        var board = TimerBoard()
        let short = board.start(seconds: 60, now: t0)!.id
        let long = board.start(seconds: 600, now: t0)!.id
        let done = board.expire(at: t0.addingTimeInterval(61))
        #expect(done.map(\.id) == [short])
        #expect(board.timer(short)?.state == .finished)
        #expect(board.timer(long)?.state == .running)
        // A finished timer can be extended, which starts it again.
        board.add(120, to: short, now: t0.addingTimeInterval(100))
        #expect(board.timer(short)?.state == .running)
        #expect(board.timer(short)?.remaining(at: t0.addingTimeInterval(100)) == 120)
    }

    @Test func missedTimersAreFlaggedAfterRelaunch() throws {
        var board = TimerBoard()
        let id = board.start(seconds: 60, now: t0)!.id
        let missed = board.expireMissed(at: t0.addingTimeInterval(3600))
        #expect(missed.map(\.id) == [id])
        #expect(board.timer(id)?.state == .missed)
        board.prune(at: t0.addingTimeInterval(3600 + TimerBoard.finishedRetention))
        #expect(board.timer(id) == nil)
    }

    @Test func persistsAcrossLaunches() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "timers-\(UUID().uuidString)/timers.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = JSONFileStore<TimerBoard>(url: url)
        #expect(store.load() == nil)
        var board = TimerBoard()
        board.start(seconds: 300, label: "tea", now: t0)
        board.stopwatch.start(at: t0)
        store.save(board)
        let loaded = try #require(store.load())
        #expect(loaded == board)
        #expect(loaded.nextRunning()?.remaining(at: t0.addingTimeInterval(60)) == 240)
        try Data("garbage".utf8).write(to: url)
        #expect(store.load() == nil)
    }

    @Test func stopwatchStartsStopsAndLaps() {
        var watch = Stopwatch()
        #expect(watch.isIdle)
        watch.lap(at: t0)
        #expect(watch.laps.isEmpty)
        watch.start(at: t0)
        watch.lap(at: t0.addingTimeInterval(10))
        watch.lap(at: t0.addingTimeInterval(25))
        #expect(watch.lapSplits == [10, 15])
        watch.stop(at: t0.addingTimeInterval(30))
        #expect(watch.elapsed(at: t0.addingTimeInterval(500)) == 30)
        watch.start(at: t0.addingTimeInterval(100))
        #expect(watch.elapsed(at: t0.addingTimeInterval(110)) == 40)
        watch.reset()
        #expect(watch.isIdle && watch.laps.isEmpty)
    }
}
