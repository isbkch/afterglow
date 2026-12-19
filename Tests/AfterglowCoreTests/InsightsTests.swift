import Foundation
import Testing
@testable import AfterglowCore

@Suite("InsightsTests")
struct InsightsTests {
    private func torontoCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto")!
        return calendar
    }

    private func makeDate(
        _ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int,
        _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0
    ) -> Date {
        calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    @Test func clipsSessionsToTheLocalDay() {
        let calendar = torontoCalendar()
        let day = makeDate(calendar, 2026, 6, 15, 12)
        let dayStart = makeDate(calendar, 2026, 6, 15)
        let nextStart = makeDate(calendar, 2026, 6, 16)
        let history = UsageHistory(sessions: [
            Session(bundleID: "a", start: makeDate(calendar, 2026, 6, 14, 23, 30), end: makeDate(calendar, 2026, 6, 15, 0, 30)),
            Session(bundleID: "b", start: makeDate(calendar, 2026, 6, 15, 23, 45), end: makeDate(calendar, 2026, 6, 16, 0, 20)),
            Session(bundleID: "c", start: makeDate(calendar, 2026, 6, 16, 1), end: makeDate(calendar, 2026, 6, 16, 2)),
            Session(bundleID: "d", start: makeDate(calendar, 2026, 6, 14, 22), end: dayStart),
        ], isSample: false)

        let timeline = DayTimeline(day: day, history: history, calendar: calendar)
        #expect(timeline.interval == DateInterval(start: dayStart, end: nextStart))
        #expect(timeline.sessions.count == 2)
        #expect(timeline.sessions[0] == Session(
            bundleID: "a", start: dayStart, end: makeDate(calendar, 2026, 6, 15, 0, 30)))
        #expect(timeline.sessions[1] == Session(
            bundleID: "b", start: makeDate(calendar, 2026, 6, 15, 23, 45), end: nextStart))
        #expect(timeline.total == 1800 + 900)
        #expect(timeline.apps == [
            AppUsage(bundleID: "a", seconds: 1800),
            AppUsage(bundleID: "b", seconds: 900),
        ])
    }

    @Test func stretchesJoinAcross59SecondDetourAndSplitAt60() {
        let calendar = torontoCalendar()
        let day = makeDate(calendar, 2026, 6, 15, 12)
        let base = makeDate(calendar, 2026, 6, 15, 9)
        func at(_ seconds: Double) -> Date { base.addingTimeInterval(seconds) }
        let history = UsageHistory(sessions: [
            Session(bundleID: "a", start: at(0), end: at(600)),
            Session(bundleID: "b", start: at(600), end: at(659)),
            Session(bundleID: "a", start: at(659), end: at(1200)),
            Session(bundleID: "a", start: at(2000), end: at(2600)),
            Session(bundleID: "b", start: at(2600), end: at(2660)),
            Session(bundleID: "a", start: at(2660), end: at(3200)),
        ], isSample: false)

        let timeline = DayTimeline(day: day, history: history, calendar: calendar)
        #expect(timeline.stretches == [
            Stretch(bundleID: "a", start: at(0), end: at(1200)),
            Stretch(bundleID: "b", start: at(600), end: at(659)),
            Stretch(bundleID: "a", start: at(2000), end: at(2600)),
            Stretch(bundleID: "b", start: at(2600), end: at(2660)),
            Stretch(bundleID: "a", start: at(2660), end: at(3200)),
        ])
        #expect(timeline.longestStretch == Stretch(bundleID: "a", start: at(0), end: at(1200)))
    }

    @Test func switchesCountAdjacentDifferentAppsUnderFiveMinutes() {
        let calendar = torontoCalendar()
        let day = makeDate(calendar, 2026, 6, 15, 12)
        let base = makeDate(calendar, 2026, 6, 15, 9)
        func at(_ seconds: Double) -> Date { base.addingTimeInterval(seconds) }
        let history = UsageHistory(sessions: [
            Session(bundleID: "a", start: at(0), end: at(100)),
            Session(bundleID: "b", start: at(150), end: at(200)), // 50 s gap, different app
            Session(bundleID: "b", start: at(200), end: at(250)), // same app
            Session(bundleID: "a", start: at(250), end: at(300)), // touching, different app
            Session(bundleID: "b", start: at(600), end: at(700)), // 300 s gap
            Session(bundleID: "c", start: at(750), end: at(800)), // 50 s gap, different app
            Session(bundleID: "c", start: at(1000), end: at(1100)), // same app
        ], isSample: false)

        let timeline = DayTimeline(day: day, history: history, calendar: calendar)
        #expect(timeline.switches == 3)
        #expect(timeline.total == 500)
    }

    @Test func usageInRangeClipsAndSorts() {
        let calendar = torontoCalendar()
        let day = makeDate(calendar, 2026, 6, 15, 12)
        let base = makeDate(calendar, 2026, 6, 15, 9)
        func at(_ seconds: Double) -> Date { base.addingTimeInterval(seconds) }
        let history = UsageHistory(sessions: [
            Session(bundleID: "a", start: at(0), end: at(300)),
            Session(bundleID: "c", start: at(300), end: at(600)),
            Session(bundleID: "b", start: at(600), end: at(900)),
        ], isSample: false)
        let timeline = DayTimeline(day: day, history: history, calendar: calendar)

        let all = timeline.usage(in: DateInterval(start: at(0), end: at(600)))
        #expect(all == [
            AppUsage(bundleID: "a", seconds: 300),
            AppUsage(bundleID: "c", seconds: 300),
        ])

        let clipped = timeline.usage(in: DateInterval(start: at(150), end: at(750)))
        #expect(clipped == [
            AppUsage(bundleID: "c", seconds: 300),
            AppUsage(bundleID: "a", seconds: 150),
            AppUsage(bundleID: "b", seconds: 150),
        ])

        #expect(timeline.usage(in: DateInterval(start: at(1000), end: at(2000))).isEmpty)
    }

    @Test func sessionAtEdges() {
        let calendar = torontoCalendar()
        let day = makeDate(calendar, 2026, 6, 15, 12)
        let base = makeDate(calendar, 2026, 6, 15, 9)
        func at(_ seconds: Double) -> Date { base.addingTimeInterval(seconds) }
        let first = Session(bundleID: "a", start: at(0), end: at(600))
        let second = Session(bundleID: "b", start: at(1200), end: at(1800))
        let history = UsageHistory(sessions: [first, second], isSample: false)
        let timeline = DayTimeline(day: day, history: history, calendar: calendar)

        #expect(timeline.session(at: at(-1)) == nil)
        #expect(timeline.session(at: at(0)) == first)
        #expect(timeline.session(at: at(599)) == first)
        #expect(timeline.session(at: at(600)) == nil)
        #expect(timeline.session(at: at(900)) == nil)
        #expect(timeline.session(at: at(1200)) == second)
        #expect(timeline.session(at: at(1799)) == second)
        #expect(timeline.session(at: at(1800)) == nil)
    }

    @Test func currentRunStartCases() {
        let calendar = torontoCalendar()
        let base = makeDate(calendar, 2026, 6, 15, 9)
        func at(_ seconds: Double) -> Date { base.addingTimeInterval(seconds) }
        func session(_ bundle: String, _ start: Double, _ end: Double) -> Session {
            Session(bundleID: bundle, start: at(start), end: at(end))
        }

        #expect(ScreenRest.currentRunStart(sessions: [], now: at(0)) == nil)

        let single = [session("a", 0, 300)]
        #expect(ScreenRest.currentRunStart(sessions: single, now: at(500)) == at(0))
        #expect(ScreenRest.currentRunStart(sessions: single, now: at(599)) == at(0))
        #expect(ScreenRest.currentRunStart(sessions: single, now: at(600)) == nil)
        #expect(ScreenRest.currentRunStart(sessions: single, now: at(1000)) == nil)
        // A session still running at `now` is clipped to `now`.
        #expect(ScreenRest.currentRunStart(sessions: [session("a", 0, 1000)], now: at(300)) == at(0))

        let chain = [session("a", 0, 100), session("b", 150, 250), session("c", 400, 500)]
        #expect(ScreenRest.currentRunStart(sessions: chain, now: at(600)) == at(0))
        #expect(ScreenRest.currentRunStart(sessions: chain, now: at(700)) == at(0))
        #expect(ScreenRest.currentRunStart(sessions: chain, now: at(800)) == nil)

        let gap299 = [session("a", 0, 100), session("b", 399, 500)]
        #expect(ScreenRest.currentRunStart(sessions: gap299, now: at(550)) == at(0))
        let gap300 = [session("a", 0, 100), session("b", 400, 500)]
        #expect(ScreenRest.currentRunStart(sessions: gap300, now: at(550)) == at(400))

        // Future sessions do not count.
        let withFuture = [session("a", 0, 100), session("b", 1000, 1100)]
        #expect(ScreenRest.currentRunStart(sessions: withFuture, now: at(350)) == at(0))
        #expect(ScreenRest.currentRunStart(sessions: withFuture, now: at(500)) == nil)
    }

    @Test func slotMapRanksAppsAndSendsTwelfthToOther() {
        let calendar = torontoCalendar()
        let base = makeDate(calendar, 2026, 6, 15, 9)
        var sessions: [Session] = []
        let names = (0..<12).map { "app.\(String(UnicodeScalar(97 + $0)!))" }
        for (index, name) in names.enumerated() {
            let seconds = Double((12 - index) * 100)
            sessions.append(Session(
                bundleID: name,
                start: base.addingTimeInterval(Double(index) * 10_000),
                end: base.addingTimeInterval(Double(index) * 10_000 + seconds)))
        }
        let map = SlotMap(history: UsageHistory(sessions: sessions, isSample: false))
        #expect(map.ranked == Array(names.prefix(11)))
        #expect(map.slot(for: names[0]) == 0)
        #expect(map.slot(for: names[10]) == 10)
        #expect(map.slot(for: names[11]) == Slots.other)
        #expect(map.slot(for: "never.seen") == Slots.other)

        let ties = SlotMap(history: UsageHistory(sessions: [
            Session(bundleID: "tie.b", start: base, end: base.addingTimeInterval(500)),
            Session(bundleID: "big", start: base.addingTimeInterval(1000), end: base.addingTimeInterval(1600)),
            Session(bundleID: "tie.a", start: base.addingTimeInterval(2000), end: base.addingTimeInterval(2500)),
        ], isSample: false))
        #expect(ties.ranked == ["big", "tie.a", "tie.b"])
        #expect(ties.slot(for: "big") == 0)
        #expect(ties.slot(for: "tie.a") == 1)
        #expect(ties.slot(for: "tie.b") == 2)
    }

    @Test func sceneBinsOfKnownSession() {
        let calendar = torontoCalendar()
        let day = makeDate(calendar, 2026, 6, 15, 12)
        let sessionStart = makeDate(calendar, 2026, 6, 15, 10)
        let sessionEnd = makeDate(calendar, 2026, 6, 15, 10, 30)
        let history = UsageHistory(sessions: [
            Session(bundleID: "com.example.a", start: sessionStart, end: sessionEnd),
        ], isSample: false)
        let timeline = DayTimeline(day: day, history: history, calendar: calendar)
        let slots = SlotMap(history: history)
        let scene = SceneData(day: timeline, slots: slots)

        #expect(scene.values.count == Slots.count * Slots.bins)
        let slot = slots.slot(for: "com.example.a")
        func value(_ minute: Int) -> SIMD2<Float> { scene.values[slot * Slots.bins + minute] }

        #expect(value(615).x > 0.99)
        #expect(value(600).x > 0.45)
        #expect(value(100).x < 1e-6)
        #expect(value(1000).x < 1e-6)

        // Light climbs while the stretch lasts: 10:20 is 20.5 minutes in at the middle of its bin, 10:05 only 5.5.
        let expectedHeight = Float(0.16 + 0.84 * pow(20.5 / 90.0, 0.6))
        #expect(abs(value(620).y - expectedHeight) < 0.02)
        #expect(value(605).y < value(615).y && value(615).y < value(625).y)

        let longerHistory = UsageHistory(sessions: [
            Session(bundleID: "com.example.a", start: sessionStart, end: makeDate(calendar, 2026, 6, 15, 11, 30)),
        ], isSample: false)
        let longerTimeline = DayTimeline(day: day, history: longerHistory, calendar: calendar)
        let longerScene = SceneData(day: longerTimeline, slots: SlotMap(history: longerHistory))
        // Same moment, same height, whatever comes later; the longer stretch then climbs on to the top.
        #expect(abs(longerScene.values[slot * Slots.bins + 610].y - value(610).y) < 0.001)
        #expect(longerScene.values[slot * Slots.bins + 685].y > 0.95)

        for entry in scene.values {
            #expect(entry.x.isFinite && entry.y.isFinite)
            #expect(entry.x >= 0 && entry.x <= 1)
            #expect(entry.y >= 0 && entry.y <= 1)
        }
        for entry in longerScene.values {
            #expect(entry.x.isFinite && entry.y.isFinite)
            #expect(entry.x >= 0 && entry.x <= 1)
            #expect(entry.y >= 0 && entry.y <= 1)
        }
    }

    @Test func dstDaysInToronto2026() {
        let calendar = torontoCalendar()

        // Spring forward: 23 hours.
        let springDay = makeDate(calendar, 2026, 3, 8, 12)
        let springInterval = calendar.dateInterval(of: .day, for: springDay)!
        #expect(springInterval.duration == 23 * 3600)
        let springStart = springInterval.start
        let springHistory = UsageHistory(sessions: [
            Session(
                bundleID: "com.example.a",
                start: springStart.addingTimeInterval(22 * 3600),
                end: springStart.addingTimeInterval(23.5 * 3600)),
        ], isSample: false)
        let springTimeline = DayTimeline(day: springDay, history: springHistory, calendar: calendar)
        #expect(springTimeline.interval.duration == 23 * 3600)
        #expect(springTimeline.total == 3600)
        #expect(springTimeline.sessions.count == 1)
        let springScene = SceneData(day: springTimeline, slots: SlotMap(history: springHistory))
        let springSlot = SlotMap(history: springHistory).slot(for: "com.example.a")
        #expect(springScene.values[springSlot * Slots.bins + 1340].x > 0.99)
        #expect(springScene.values[springSlot * Slots.bins + 1420].x < 1e-6)
        #expect(springScene.values.count == Slots.count * Slots.bins)
        for entry in springScene.values {
            #expect(entry.x.isFinite && entry.y.isFinite)
            #expect(entry.x >= 0 && entry.x <= 1 && entry.y >= 0 && entry.y <= 1)
        }

        // Fall back: 25 hours.
        let fallDay = makeDate(calendar, 2026, 11, 1, 12)
        let fallInterval = calendar.dateInterval(of: .day, for: fallDay)!
        #expect(fallInterval.duration == 25 * 3600)
        let fallStart = fallInterval.start
        let fallHistory = UsageHistory(sessions: [
            Session(
                bundleID: "com.example.a",
                start: fallStart.addingTimeInterval(23 * 3600 + 50 * 60),
                end: fallStart.addingTimeInterval(24 * 3600)),
            Session(
                bundleID: "com.example.b",
                start: fallStart.addingTimeInterval(24 * 3600),
                end: fallStart.addingTimeInterval(24.5 * 3600)),
        ], isSample: false)
        let fallTimeline = DayTimeline(day: fallDay, history: fallHistory, calendar: calendar)
        #expect(fallTimeline.interval.duration == 25 * 3600)
        #expect(fallTimeline.total == 600 + 1800)
        let fallSlots = SlotMap(history: fallHistory)
        let fallScene = SceneData(day: fallTimeline, slots: fallSlots)
        let slotA = fallSlots.slot(for: "com.example.a")
        let slotB = fallSlots.slot(for: "com.example.b")
        #expect(fallScene.values[slotA * Slots.bins + 1435].x > 0.95)
        // Minutes 1440 and beyond on a 25 h day are ignored.
        for minute in 0..<Slots.bins {
            #expect(fallScene.values[slotB * Slots.bins + minute].x < 1e-6)
            #expect(fallScene.values[slotB * Slots.bins + minute].y < 1e-6)
        }
        for entry in fallScene.values {
            #expect(entry.x.isFinite && entry.y.isFinite)
            #expect(entry.x >= 0 && entry.x <= 1 && entry.y >= 0 && entry.y <= 1)
        }
    }

    @Test func sampleHistoryIsDeterministicOrderedAndNeverInTheFuture() {
        let calendar = torontoCalendar()
        let now = makeDate(calendar, 2026, 6, 15, 15, 30)
        let first = SampleHistory.make(now: now, calendar: calendar)
        let second = SampleHistory.make(now: now, calendar: calendar)
        #expect(first.isSample)
        #expect(first.sessions == second.sessions)
        #expect(!first.sessions.isEmpty)

        let known = Set([
            "com.apple.dt.Xcode", "com.apple.Safari", "com.apple.freeform", "com.apple.FaceTime",
            "com.apple.mail", "com.apple.Terminal", "com.apple.Notes", "com.apple.Music",
            "com.apple.iCal", "com.apple.MobileSMS", "com.apple.Photos",
        ])
        for (index, session) in first.sessions.enumerated() {
            #expect(session.end > session.start)
            #expect(session.end <= now)
            #expect(known.contains(session.bundleID))
            if index > 0 {
                #expect(session.start >= first.sessions[index - 1].end)
            }
        }

        let dayStarts = Set(first.sessions.map { calendar.startOfDay(for: $0.start) })
        let todayStart = calendar.startOfDay(for: now)
        #expect(dayStarts.count == 28)
        let earliest = calendar.date(byAdding: .day, value: -27, to: todayStart)!
        #expect(dayStarts.min() == earliest)
        #expect(dayStarts.max() == todayStart)

        for dayStart in dayStarts {
            let weekday = calendar.component(.weekday, from: dayStart)
            let isWeekend = weekday == 1 || weekday == 7
            let timeline = DayTimeline(day: dayStart, history: first, calendar: calendar)
            if isWeekend {
                #expect(timeline.total >= 90 * 60 - 0.01)
                #expect(timeline.total <= 180 * 60 + 0.01)
            } else if dayStart < todayStart {
                let deepBlocks = timeline.stretches.filter { $0.seconds >= 50 * 60 - 0.01 }
                #expect(deepBlocks.count >= 2)
                #expect(timeline.total > 60 * 60)
            }
        }

        // A later `now` only cuts the current day later; earlier days stay identical.
        let laterNow = makeDate(calendar, 2026, 6, 15, 18, 0)
        let later = SampleHistory.make(now: laterNow, calendar: calendar)
        let earlierDays = first.sessions.filter { calendar.startOfDay(for: $0.start) < todayStart }
        let laterDays = later.sessions.filter { calendar.startOfDay(for: $0.start) < todayStart }
        #expect(earlierDays == laterDays)
    }
}
