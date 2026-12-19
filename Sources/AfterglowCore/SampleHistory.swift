import Foundation

public enum SampleHistory {
    private static let mainApps = [
        "com.apple.dt.Xcode", "com.apple.Safari", "com.apple.freeform",
        "com.apple.Terminal", "com.apple.Notes",
    ]
    private static let detourApps = [
        "com.apple.FaceTime", "com.apple.Safari", "com.apple.Terminal", "com.apple.Notes",
    ]
    private static let burstApps = [
        "com.apple.FaceTime", "com.apple.MobileSMS", "com.apple.mail", "com.apple.iCal",
    ]
    private static let eveningApps = [
        "com.apple.Safari", "com.apple.Notes", "com.apple.Photos", "com.apple.mail", "com.apple.Music",
    ]
    private static let weekendApps = [
        "com.apple.Safari", "com.apple.Photos", "com.apple.Notes", "com.apple.freeform",
        "com.apple.Music", "com.apple.dt.Xcode",
    ]

    /// 28 believable, deterministic days ending at `now`, shown until access is granted.
    public static func make(now: Date, calendar: Calendar = .current) -> UsageHistory {
        let today = calendar.dateInterval(of: .day, for: now)!
        var sessions: [Session] = []
        for offset in stride(from: 27, through: 0, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today.start) else { continue }
            let interval = calendar.dateInterval(of: .day, for: day)!
            let parts = calendar.dateComponents([.year, .month, .day], from: interval.start)
            let dayNumber = UInt64((parts.year ?? 2000) * 10000 + (parts.month ?? 1) * 100 + (parts.day ?? 1))
            var rng = SplitMix64(seed: dayNumber)
            let weekday = calendar.component(.weekday, from: interval.start)
            let isWeekend = weekday == 1 || weekday == 7
            let dayLength = interval.duration / 60
            let planned = isWeekend
                ? weekendDay(&rng, dayLength: dayLength)
                : weekdayDay(&rng, dayLength: dayLength)

            for plan in planned {
                let start = interval.start.addingTimeInterval(plan.start * 60)
                var end = interval.start.addingTimeInterval(plan.end * 60)
                guard start < now else { continue }
                if end > now { end = now }
                if end > interval.end { end = interval.end }
                guard end > start else { continue }
                sessions.append(Session(bundleID: plan.bundleID, start: start, end: end))
            }
        }
        sessions.sort { a, b in
            if a.start != b.start { return a.start < b.start }
            return a.end < b.end
        }
        return UsageHistory(sessions: sessions, isSample: true)
    }

    private struct Plan {
        let bundleID: String
        let start: Double
        let end: Double
    }

    private static func weekdayDay(_ rng: inout SplitMix64, dayLength: Double) -> [Plan] {
        var plans: [Plan] = []
        let mainApp = mainApps[rng.int(in: 0...(mainApps.count - 1))]
        let startMinute = 460 + Double(rng.int(in: -12...12))
        let endMinute = min(dayLength - 60, 1110 + Double(rng.int(in: -20...20)))
        let lunchStart = 720 + Double(rng.int(in: -20...20))
        let lunchLength = Double(rng.int(in: 40...70))
        let lunchEnd = lunchStart + lunchLength

        let totalBlocks = rng.chance(0.5) ? 3 : 2
        let morningBlocks = totalBlocks == 2 ? 1 : rng.int(in: 1...2)
        let afternoonBlocks = totalBlocks - morningBlocks

        plans += scheduleWindow(blocks: morningBlocks, start: startMinute, end: lunchStart, mainApp: mainApp, rng: &rng)
        plans += scheduleWindow(blocks: afternoonBlocks, start: lunchEnd, end: endMinute, mainApp: mainApp, rng: &rng)

        if rng.chance(0.7) {
            let length = Double(rng.int(in: 40...90))
            var start = 1260 + Double(rng.int(in: -25...25))
            if start + length > dayLength { start = dayLength - length }
            if start > endMinute + 20 && start + length <= dayLength {
                let app = eveningApps[rng.int(in: 0...(eveningApps.count - 1))]
                plans.append(Plan(bundleID: app, start: start, end: start + length))
            }
        }
        return plans
    }

    /// Fills a working window: deep blocks with scattered stretches of short visits before, between and after.
    private static func scheduleWindow(
        blocks: Int, start: Double, end: Double, mainApp: String, rng: inout SplitMix64
    ) -> [Plan] {
        var plans: [Plan] = []
        var cursor = start
        for index in 0..<blocks {
            cursor = scatter(from: cursor, minutes: Double(rng.int(in: 8...26)), limit: end, rng: &rng, into: &plans)
            let remainingBlocks = Double(blocks - index)
            let share = (end - cursor) / remainingBlocks - 20
            guard share >= 25 else { break }
            let length = min(Double(rng.int(in: 50...110)), share)
            // The day leans on one app, but not every block is spent in it.
            let app = rng.chance(0.45) ? mainApp : mainApps[rng.int(in: 0...(mainApps.count - 1))]
            emitBlock(bundleID: app, start: cursor, end: cursor + length, rng: &rng, into: &plans)
            cursor += length
        }
        while end - cursor > 12 {
            cursor = scatter(from: cursor, minutes: min(end - cursor, 30), limit: end, rng: &rng, into: &plans)
            cursor += Double(rng.int(in: 2...14))
        }
        return plans
    }

    private static func scatter(
        from start: Double, minutes: Double, limit: Double, rng: inout SplitMix64, into plans: inout [Plan]
    ) -> Double {
        var cursor = start
        let stop = min(start + minutes, limit)
        var previous = ""
        while stop - cursor >= 1 {
            let choices = (burstApps + mainApps).filter { $0 != previous }
            let app = choices[rng.int(in: 0...(choices.count - 1))]
            let length = min(1 + 7 * rng.double(), stop - cursor)
            plans.append(Plan(bundleID: app, start: cursor, end: cursor + length))
            previous = app
            cursor += length
            if rng.chance(0.2) { cursor += 2 * rng.double() }
        }
        return max(cursor, start)
    }

    private static func emitBlock(
        bundleID: String, start: Double, end: Double, rng: inout SplitMix64, into plans: inout [Plan]
    ) {
        guard rng.chance(0.3) else {
            plans.append(Plan(bundleID: bundleID, start: start, end: end))
            return
        }
        let length = end - start
        let split = start + length * (0.3 + 0.4 * rng.double())
        let detourSeconds = Double(rng.int(in: 12...45))
        let detourMinutes = detourSeconds / 60
        let candidates = detourApps.filter { $0 != bundleID }
        let detourApp = candidates[rng.int(in: 0...(candidates.count - 1))]
        plans.append(Plan(bundleID: bundleID, start: start, end: split))
        plans.append(Plan(bundleID: detourApp, start: split, end: split + detourMinutes))
        plans.append(Plan(bundleID: bundleID, start: split + detourMinutes, end: end))
    }

    private static func weekendDay(_ rng: inout SplitMix64, dayLength: Double) -> [Plan] {
        let totalMinutes = rng.int(in: 90...180)
        var plans: [Plan] = []
        let start = Double(rng.int(in: 600...840))
        if rng.chance(0.5) && totalMinutes >= 100 {
            let firstLength = totalMinutes / 2
            let secondLength = totalMinutes - firstLength
            let gap = Double(rng.int(in: 5...25))
            let firstApp = weekendApps[rng.int(in: 0...(weekendApps.count - 1))]
            let secondApp = rng.chance(0.5)
                ? firstApp
                : weekendApps[rng.int(in: 0...(weekendApps.count - 1))]
            plans.append(Plan(bundleID: firstApp, start: start, end: start + Double(firstLength)))
            let secondStart = start + Double(firstLength) + gap
            plans.append(Plan(bundleID: secondApp, start: secondStart, end: secondStart + Double(secondLength)))
        } else {
            let app = weekendApps[rng.int(in: 0...(weekendApps.count - 1))]
            plans.append(Plan(bundleID: app, start: start, end: start + Double(totalMinutes)))
        }
        return plans.filter { $0.end <= dayLength }
    }
}

private struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func double() -> Double {
        Double(next() >> 11) * (1.0 / 9007199254740992.0)
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        guard range.lowerBound < range.upperBound else { return range.lowerBound }
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(next() % span)
    }

    mutating func chance(_ probability: Double) -> Bool {
        double() < probability
    }
}
