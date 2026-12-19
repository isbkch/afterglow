import Foundation

/// What Afterglow itself saw while running: when it was watching, and when nobody was there.
/// Holds times only, never apps.
public struct PresenceLog: Codable, Equatable, Sendable {
    /// No input for this long means away, counted from the last sign of someone.
    public static let idleLimit: TimeInterval = 5 * 60
    /// A playing video or a call stands in for input, up to this long.
    public static let passiveLimit: TimeInterval = 3 * 60 * 60
    /// Two looks further apart than this leave the time between them unwatched.
    static let longestGap: TimeInterval = 150
    static let kept: TimeInterval = 35 * 24 * 60 * 60

    public private(set) var watched: [DateInterval] = []
    public private(set) var away: [DateInterval] = []
    private var lastLook: Date?
    private var lastSeen: Date?

    public init() {}

    public mutating func record(now: Date, lastInput: Date, isPlaying: Bool) {
        var seen = max(min(lastInput, now), lastSeen ?? .distantPast)
        if isPlaying, now.timeIntervalSince(lastInput) < Self.passiveLimit { seen = now }
        // A clock set back would leave a sign of life in the future.
        seen = min(seen, now)

        if let look = lastLook, now > look, now.timeIntervalSince(look) <= Self.longestGap {
            Self.extend(&watched, with: DateInterval(start: look, end: now))
        }
        if now.timeIntervalSince(seen) >= Self.idleLimit {
            Self.extend(&away, with: DateInterval(start: seen, end: now))
        }
        lastLook = now
        lastSeen = seen

        let oldest = now.addingTimeInterval(-Self.kept)
        watched.removeAll { $0.end < oldest }
        away.removeAll { $0.end < oldest }
    }

    private static func extend(_ intervals: inout [DateInterval], with new: DateInterval) {
        intervals = merged(intervals + [new])
    }

    static func merged(_ intervals: [DateInterval]) -> [DateInterval] {
        var result: [DateInterval] = []
        for interval in intervals.sorted(by: { $0.start < $1.start }) {
            if let last = result.last, interval.start <= last.end {
                result[result.count - 1].end = max(last.end, interval.end)
            } else {
                result.append(interval)
            }
        }
        return result
    }
}

extension UsageHistory {
    /// More than this in one app without a single switch, and unwatched, is taken as left open.
    public static let leftOpenLimit: TimeInterval = 3 * 60 * 60

    /// Moves time with nobody there out of `sessions` and into `leftOpen`. What Afterglow watched is
    /// trusted; only time it did not watch is judged by how long it ran without a switch.
    public func separatingLeftOpen(_ log: PresenceLog) -> UsageHistory {
        let known = PresenceLog.merged(log.watched + log.away)
        var present: [Session] = []
        var idle = leftOpen

        var index = 0
        while index < sessions.count {
            // Midnight splits a session in two, so a run is judged across its pieces.
            var end = index + 1
            while end < sessions.count,
                  sessions[end].bundleID == sessions[index].bundleID,
                  sessions[end].start.timeIntervalSince(sessions[end - 1].end) <= 2 {
                end += 1
            }
            let run = sessions[index..<end]
            let unwatched = run.flatMap { Self.split($0, by: known).outside }
            let abandoned = unwatched.reduce(0) { $0 + $1.seconds } > Self.leftOpenLimit

            for session in run {
                let presence = Self.split(session, by: log.away)
                idle += presence.inside
                for piece in presence.outside {
                    guard abandoned else { present.append(piece); continue }
                    let parts = Self.split(piece, by: known)
                    present += parts.inside
                    idle += parts.outside
                }
            }
            index = end
        }
        return UsageHistory(
            sessions: present.filter { $0.seconds >= 1 }.sorted { $0.start < $1.start },
            leftOpen: idle.sorted { $0.start < $1.start },
            isSample: isSample)
    }

    /// `intervals` must be sorted and must not overlap.
    private static func split(_ session: Session, by intervals: [DateInterval]) -> (inside: [Session], outside: [Session]) {
        var inside: [Session] = []
        var outside: [Session] = []
        var cursor = session.start
        for interval in intervals where interval.end > session.start && interval.start < session.end {
            let start = max(interval.start, cursor)
            let end = min(interval.end, session.end)
            if start > cursor { outside.append(Session(bundleID: session.bundleID, start: cursor, end: start)) }
            if end > start { inside.append(Session(bundleID: session.bundleID, start: start, end: end)) }
            cursor = max(cursor, end)
        }
        if session.end > cursor { outside.append(Session(bundleID: session.bundleID, start: cursor, end: session.end)) }
        return (inside, outside)
    }
}
