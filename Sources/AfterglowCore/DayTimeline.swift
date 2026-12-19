import Foundation

/// One local calendar day, ready to show.
public struct DayTimeline: Sendable {
    public let interval: DateInterval
    public let sessions: [Session]
    /// Not part of any total, stretch or switch.
    public let leftOpen: [Session]
    public let stretches: [Stretch]
    public let apps: [AppUsage]
    public let total: TimeInterval
    public let longestStretch: Stretch?
    public let switches: Int

    public init(day: Date, history: UsageHistory, calendar: Calendar = .current) {
        let dayInterval = calendar.dateInterval(of: .day, for: day)!
        interval = dayInterval

        let clipped = DayTimeline.clip(history.sessions, to: dayInterval)
        sessions = clipped
        leftOpen = DayTimeline.clip(history.leftOpen, to: dayInterval)

        // Consecutive sessions of one app join into a stretch while every detour
        // (end of one session of that app to the start of its next) stays under the limit.
        var grouped: [String: [Session]] = [:]
        for session in clipped {
            grouped[session.bundleID, default: []].append(session)
        }
        var built: [Stretch] = []
        for (bundleID, appSessions) in grouped {
            var firstStart = appSessions[0].start
            var lastEnd = appSessions[0].end
            for session in appSessions.dropFirst() {
                if session.start.timeIntervalSince(lastEnd) < Stretch.allowedDetour {
                    lastEnd = max(lastEnd, session.end)
                } else {
                    built.append(Stretch(bundleID: bundleID, start: firstStart, end: lastEnd))
                    firstStart = session.start
                    lastEnd = session.end
                }
            }
            built.append(Stretch(bundleID: bundleID, start: firstStart, end: lastEnd))
        }
        built.sort { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.end != b.end { return a.end < b.end }
            return a.bundleID < b.bundleID
        }
        stretches = built

        var secondsByApp: [String: TimeInterval] = [:]
        var totalSeconds: TimeInterval = 0
        for session in clipped {
            secondsByApp[session.bundleID, default: 0] += session.seconds
            totalSeconds += session.seconds
        }
        total = totalSeconds
        apps = DayTimeline.rankedUsage(secondsByApp)

        var longest: Stretch?
        for stretch in built {
            if longest == nil || stretch.seconds > longest!.seconds {
                longest = stretch
            }
        }
        longestStretch = longest

        var count = 0
        if clipped.count > 1 {
            for index in 1..<clipped.count {
                let previous = clipped[index - 1]
                let current = clipped[index]
                let gap = current.start.timeIntervalSince(previous.end)
                if previous.bundleID != current.bundleID && gap < 5 * 60 {
                    count += 1
                }
            }
        }
        switches = count
    }

    private static func clip(_ sessions: [Session], to day: DateInterval) -> [Session] {
        var clipped: [Session] = []
        for session in sessions where session.end > session.start {
            let start = max(session.start, day.start)
            let end = min(session.end, day.end)
            guard end > start else { continue }
            clipped.append(Session(bundleID: session.bundleID, start: start, end: end))
        }
        return clipped.sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.end != b.end { return a.end < b.end }
            return a.bundleID < b.bundleID
        }
    }

    public var leftOpenTotal: TimeInterval { leftOpen.reduce(0) { $0 + $1.seconds } }

    /// Minutes after local midnight, by elapsed time.
    public func minute(of date: Date) -> Double { date.timeIntervalSince(interval.start) / 60 }
    public func date(atMinute minute: Double) -> Date { interval.start.addingTimeInterval(minute * 60) }

    public func session(at date: Date) -> Session? {
        var low = 0
        var high = sessions.count
        // First session whose start is after `date`; the candidate is just before it.
        while low < high {
            let mid = low + (high - low) / 2
            if sessions[mid].start <= date {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let index = low - 1
        guard index >= 0 else { return nil }
        let candidate = sessions[index]
        if date >= candidate.start && date < candidate.end {
            return candidate
        }
        return nil
    }

    public func leftOpenSession(at date: Date) -> Session? {
        leftOpen.first { $0.start <= date && date < $0.end }
    }

    /// Usage inside a range, sessions clipped to it, most used first.
    public func usage(in range: DateInterval) -> [AppUsage] {
        guard range.end > range.start else { return [] }
        var secondsByApp: [String: TimeInterval] = [:]
        for session in sessions {
            let start = max(session.start, range.start)
            let end = min(session.end, range.end)
            guard end > start else { continue }
            secondsByApp[session.bundleID, default: 0] += end.timeIntervalSince(start)
        }
        return DayTimeline.rankedUsage(secondsByApp)
    }

    private static func rankedUsage(_ secondsByApp: [String: TimeInterval]) -> [AppUsage] {
        secondsByApp
            .filter { $0.value > 0 }
            .map { AppUsage(bundleID: $0.key, seconds: $0.value) }
            .sorted { a, b in
                if a.seconds != b.seconds { return a.seconds > b.seconds }
                return a.bundleID < b.bundleID
            }
    }
}

public enum ScreenRest {
    public static let breakLength: TimeInterval = 5 * 60
    /// Start of the current run of screen use with no gap of `breakLength` or more; nil when already resting.
    public static func currentRunStart(sessions: [Session], now: Date) -> Date? {
        // Last session that had started by `now`.
        var index: Int?
        var low = 0
        var high = sessions.count
        while low < high {
            let mid = low + (high - low) / 2
            if sessions[mid].start <= now {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low > 0 { index = low - 1 }
        guard var current = index else { return nil }

        let latestEnd = min(sessions[current].end, now)
        if now.timeIntervalSince(latestEnd) >= breakLength { return nil }

        var runStart = sessions[current].start
        while current > 0 {
            let previous = sessions[current - 1]
            let gap = runStart.timeIntervalSince(previous.end)
            if gap >= breakLength { break }
            runStart = min(runStart, previous.start)
            current -= 1
        }
        return runStart
    }
}
