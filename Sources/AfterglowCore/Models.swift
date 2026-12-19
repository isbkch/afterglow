import Foundation

/// One uninterrupted period with a single app in front.
public struct Session: Hashable, Sendable {
    public let bundleID: String
    public let start: Date
    public let end: Date
    public var seconds: TimeInterval { end.timeIntervalSince(start) }

    public init(bundleID: String, start: Date, end: Date) {
        self.bundleID = bundleID
        self.start = start
        self.end = end
    }
}

/// Everything read from Screen Time: sorted by start, never overlapping.
public struct UsageHistory: Sendable {
    public var sessions: [Session]
    /// Apps that stayed in front with nobody there. Shown faintly, never counted.
    public var leftOpen: [Session]
    public var isSample: Bool

    public init(sessions: [Session], leftOpen: [Session] = [], isSample: Bool) {
        self.sessions = sessions
        self.leftOpen = leftOpen
        self.isSample = isSample
    }
}

/// Time in one app, allowing detours shorter than `Stretch.allowedDetour`.
public struct Stretch: Hashable, Sendable {
    public static let allowedDetour: TimeInterval = 60
    public let bundleID: String
    public let start: Date
    public let end: Date
    public var seconds: TimeInterval { end.timeIntervalSince(start) }

    public init(bundleID: String, start: Date, end: Date) {
        self.bundleID = bundleID
        self.start = start
        self.end = end
    }
}

public struct AppUsage: Hashable, Sendable, Identifiable {
    public let bundleID: String
    public let seconds: TimeInterval
    public var id: String { bundleID }

    public init(bundleID: String, seconds: TimeInterval) {
        self.bundleID = bundleID
        self.seconds = seconds
    }
}

/// Fixed light slots shared by the insights, the shader and the interface.
public enum Slots {
    /// 0...10 are the most used apps of the whole history; 11 is every other app.
    public static let count = 12
    public static let other = 11
    /// One bin per minute of a day.
    public static let bins = 1440
}
