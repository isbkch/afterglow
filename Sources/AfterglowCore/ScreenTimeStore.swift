import Foundation

public enum ScreenTimeError: Error, Equatable {
    /// macOS refused the read: the app has no Full Disk Access.
    case needsFullDiskAccess
    /// The stores are readable but hold no app usage.
    case noUsage
    /// The stores are readable but not in a layout this version understands.
    case unsupported(String)
}

/// Where macOS keeps Screen Time's app usage. Replaced by fixtures in tests.
public struct ScreenTimePaths: Sendable {
    public var knowledgeDB: URL
    public var biomeInFocusLocal: URL

    public init(knowledgeDB: URL, biomeInFocusLocal: URL) {
        self.knowledgeDB = knowledgeDB
        self.biomeInFocusLocal = biomeInFocusLocal
    }

    public static var standard: ScreenTimePaths {
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        return ScreenTimePaths(
            knowledgeDB: library.appendingPathComponent("Application Support/Knowledge/knowledgeC.db"),
            biomeInFocusLocal: library.appendingPathComponent("Biome/streams/restricted/App.InFocus/local"))
    }
}

enum SessionLimits {
    static let maxDuration: TimeInterval = 12 * 60 * 60

    static func isValid(_ session: Session) -> Bool {
        let seconds = session.seconds
        return seconds > 0 && seconds <= maxDuration
    }
}

enum StoreAccess {
    static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError { return true }
        if ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EPERM) || ns.code == Int(EACCES)) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error {
            return isPermissionError(underlying)
        }
        return false
    }

    /// nil when the path can be opened for reading, otherwise the errno.
    static func openErrno(atPath path: String) -> Int32? {
        let fd = path.withCString { open($0, O_RDONLY) }
        if fd >= 0 {
            close(fd)
            return nil
        }
        return errno
    }

    static func isDenied(path: String) -> Bool {
        guard let error = openErrno(atPath: path) else { return false }
        return error == EPERM || error == EACCES
    }
}

public enum ScreenTimeStore {
    private static let excludedBundleIDs: Set<String> = [
        "com.apple.loginwindow",
        "com.apple.ScreenSaver.Engine",
        "com.apple.screencaptureui",
    ]

    public static func load(paths: ScreenTimePaths = .standard, calendar: Calendar = .current) throws -> UsageHistory {
        let knowledge = KnowledgeReader.read(database: paths.knowledgeDB)
        let biome = BiomeReader.read(folder: paths.biomeInFocusLocal)

        let knowledgeSessions = knowledge.sessions.filter { !excludedBundleIDs.contains($0.bundleID) }
        let biomeSessions = biome.sessions.filter { !excludedBundleIDs.contains($0.bundleID) }

        let chosen = chooseByDay(knowledge: knowledgeSessions, biome: biomeSessions, calendar: calendar)
        let sessions = finalize(chosen, calendar: calendar)

        guard !sessions.isEmpty else {
            if knowledge.denied || biome.denied {
                throw ScreenTimeError.needsFullDiskAccess
            }
            if let message = knowledge.unsupported.first ?? biome.unsupported.first {
                throw ScreenTimeError.unsupported(message)
            }
            throw ScreenTimeError.noUsage
        }
        return UsageHistory(sessions: sessions, isSample: false)
    }

    /// Splits sessions at local midnight and keeps, for each local day, the store with more seconds.
    static func chooseByDay(knowledge: [Session], biome: [Session], calendar: Calendar) -> [Session] {
        struct DayBucket {
            var sessions: [Session] = []
            var seconds: TimeInterval = 0
        }

        func bucketize(_ sessions: [Session]) -> [Date: DayBucket] {
            var buckets: [Date: DayBucket] = [:]
            for session in sessions {
                for piece in splitAtMidnight(session, calendar: calendar) {
                    buckets[piece.day, default: DayBucket()].sessions.append(piece.session)
                    buckets[piece.day, default: DayBucket()].seconds += piece.session.seconds
                }
            }
            return buckets
        }

        let knowledgeBuckets = bucketize(knowledge)
        let biomeBuckets = bucketize(biome)
        let days = Set(knowledgeBuckets.keys).union(biomeBuckets.keys).sorted()
        var result: [Session] = []
        for day in days {
            let knowledgeTotal = knowledgeBuckets[day]?.seconds ?? 0
            let biomeTotal = biomeBuckets[day]?.seconds ?? 0
            let chosen = knowledgeTotal >= biomeTotal
                ? knowledgeBuckets[day]?.sessions ?? []
                : biomeBuckets[day]?.sessions ?? []
            result.append(contentsOf: chosen)
        }
        return result
    }

    static func splitAtMidnight(_ session: Session, calendar: Calendar) -> [(day: Date, session: Session)] {
        var pieces: [(day: Date, session: Session)] = []
        var cursor = session.start
        while cursor < session.end {
            let dayStart = calendar.startOfDay(for: cursor)
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) else { break }
            let pieceEnd = min(session.end, nextDay)
            guard pieceEnd > cursor else { break }
            pieces.append((dayStart, Session(bundleID: session.bundleID, start: cursor, end: pieceEnd)))
            cursor = pieceEnd
        }
        return pieces
    }

    static func finalize(_ sessions: [Session], calendar: Calendar) -> [Session] {
        let sorted = sessions.enumerated().sorted { left, right in
            if left.element.start != right.element.start { return left.element.start < right.element.start }
            if left.element.end != right.element.end { return left.element.end > right.element.end }
            return left.offset < right.offset
        }.map(\.element)

        var clipped: [Session] = []
        clipped.reserveCapacity(sorted.count)
        for index in sorted.indices {
            var end = sorted[index].end
            if index + 1 < sorted.count {
                end = min(end, sorted[index + 1].start)
            }
            if end > sorted[index].start {
                clipped.append(Session(bundleID: sorted[index].bundleID, start: sorted[index].start, end: end))
            }
        }

        var merged: [Session] = []
        merged.reserveCapacity(clipped.count)
        for session in clipped {
            if let last = merged.last,
               last.bundleID == session.bundleID,
               calendar.startOfDay(for: last.start) == calendar.startOfDay(for: session.start) {
                let gap = session.start.timeIntervalSince(last.end)
                if gap >= 0 && gap <= 2 {
                    merged[merged.count - 1] = Session(
                        bundleID: last.bundleID,
                        start: last.start,
                        end: max(last.end, session.end))
                    continue
                }
            }
            merged.append(session)
        }

        return merged.filter { $0.seconds >= 1 }
    }
}
