import Foundation
import Testing
@testable import AfterglowCore

private let midnight = Date(timeIntervalSinceReferenceDate: 800_064_000) // 00:00 UTC
private func at(_ hour: Double) -> Date { midnight.addingTimeInterval(hour * 3600) }
private func session(_ app: String, _ start: Double, _ end: Double) -> Session {
    Session(bundleID: app, start: at(start), end: at(end))
}
private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

/// Looks once a minute, as the app does.
private func watch(_ log: inout PresenceLog, from: Double, to: Double, input: (Date) -> Date, playing: (Date) -> Bool = { _ in false }) {
    for minute in 0...Int(((to - from) * 60).rounded()) {
        let now = at(from).addingTimeInterval(Double(minute) * 60)
        log.record(now: now, lastInput: input(now), isPlaying: playing(now))
    }
}

struct PresenceTests {
    @Test func anUnwatchedNightInOneAppIsLeftOpenAndCountsAsABreak() {
        let history = UsageHistory(sessions: [
            session("a", 0, 0.5), session("zima", 0.5, 10.5), session("a", 10.5, 11),
        ], isSample: false).separatingLeftOpen(PresenceLog())
        #expect(history.sessions == [session("a", 0, 0.5), session("a", 10.5, 11)])
        #expect(history.leftOpen == [session("zima", 0.5, 10.5)])

        let day = DayTimeline(day: midnight, history: history, calendar: utc)
        #expect(day.total == 3600)
        #expect(day.leftOpenTotal == 36000)
        #expect(day.longestStretch?.bundleID == "a")
        #expect(day.switches == 0)
        #expect(day.session(at: at(3)) == nil)
        #expect(day.leftOpenSession(at: at(3))?.bundleID == "zima")
        #expect(ScreenRest.currentRunStart(sessions: history.sessions, now: at(11)) == at(10.5))
    }

    @Test func threeHoursExactlyIsKept() {
        let history = UsageHistory(sessions: [session("film", 20, 23)], isSample: false)
        #expect(history.separatingLeftOpen(PresenceLog()).sessions == history.sessions)
    }

    @Test func aRunIsJudgedAcrossMidnight() {
        let pieces = [session("a", -2, 0), session("a", 0, 1.5)]
        let history = UsageHistory(sessions: pieces, isSample: false).separatingLeftOpen(PresenceLog())
        #expect(history.sessions.isEmpty)
        #expect(history.leftOpen == pieces)
    }

    @Test func watchedWorkIsKeptHoweverLong() {
        var log = PresenceLog()
        watch(&log, from: 9, to: 14, input: { $0 })
        let history = UsageHistory(sessions: [session("xcode", 9, 14)], isSample: false)
        #expect(log.away.isEmpty)
        #expect(history.separatingLeftOpen(log).sessions == history.sessions)
    }

    @Test func idleTimeIsCutFromTheLastInput() {
        var log = PresenceLog()
        watch(&log, from: 9, to: 11, input: { now in now < at(10) ? now : (now < at(10.5) ? at(10) : now) })
        let history = UsageHistory(sessions: [session("a", 9, 11)], isSample: false).separatingLeftOpen(log)
        let returned = at(10.5).addingTimeInterval(-60)
        #expect(history.leftOpen == [Session(bundleID: "a", start: at(10), end: returned)])
        #expect(history.sessions == [session("a", 9, 10), Session(bundleID: "a", start: returned, end: at(11))])
    }

    @Test func aShortPauseIsNotAway() {
        var log = PresenceLog()
        watch(&log, from: 9, to: 9 + 4.0 / 60, input: { _ in at(9) })
        #expect(log.away.isEmpty)
        log.record(now: at(9).addingTimeInterval(300), lastInput: at(9), isPlaying: false)
        #expect(log.away == [DateInterval(start: at(9), duration: 300)])
    }

    @Test func aFilmCountsUntilItEndsEvenAfterARelaunch() throws {
        var log = PresenceLog()
        watch(&log, from: 20, to: 22, input: { _ in at(20) }, playing: { _ in true })
        #expect(log.away.isEmpty)
        log = try JSONDecoder().decode(PresenceLog.self, from: JSONEncoder().encode(log))
        watch(&log, from: 22, to: 23, input: { _ in at(20) })
        #expect(log.away == [DateInterval(start: at(22), end: at(23))])
    }

    @Test func videoPlayingAllNightStopsCountingAfterThreeHours() {
        var log = PresenceLog()
        watch(&log, from: 0, to: 8, input: { _ in at(0) }, playing: { _ in true })
        #expect(log.away == [DateInterval(start: at(3).addingTimeInterval(-60), end: at(8))])
    }

    @Test func onlyTheUnwatchedPartOfALongRunIsGuessed() {
        var log = PresenceLog()
        watch(&log, from: 10, to: 11, input: { $0 })
        let history = UsageHistory(sessions: [session("a", 0, 11)], isSample: false).separatingLeftOpen(log)
        #expect(history.sessions == [session("a", 10, 11)])
        #expect(history.leftOpen == [session("a", 0, 10)])
    }

    @Test func timeBetweenDistantLooksIsUnwatched() {
        var log = PresenceLog()
        log.record(now: at(1), lastInput: at(1), isPlaying: false)
        log.record(now: at(9), lastInput: at(9), isPlaying: false)
        #expect(log.watched.isEmpty && log.away.isEmpty)
    }

    @Test func leftOpenLightIsFaintAndLow() {
        let history = UsageHistory(sessions: [session("a", 12, 14)], leftOpen: [session("a", 2, 8)], isSample: false)
        let data = SceneData(day: DayTimeline(day: midnight, history: history, calendar: utc), slots: SlotMap(history: history))
        let faint = data.values[5 * 60], used = data.values[13 * 60]
        #expect(abs(faint.x - 0.28) < 0.001 && abs(faint.y - 0.10) < 0.001)
        #expect(used.x > 0.99 && used.y > 0.5)
    }
}
