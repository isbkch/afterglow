import AfterglowCore
import AppKit
import Foundation
import Observation

struct DayStar: Identifiable, Sendable {
    let date: Date
    let total: TimeInterval
    var id: Date { date }
}

struct DayBuild: Sendable {
    let timeline: DayTimeline
    let reflection: DayTimeline
    let slots: SlotMap
    let todayData: SceneData
    let reflectionData: SceneData
    let stars: [DayStar]
}

enum HoverInfo {
    case app(Session, Stretch)
    case leftOpen(Session)
    case away
}

@MainActor
@Observable
final class DayModel {
    enum Access: Equatable {
        case loading
        case granted
        case needed
        case noUsage
        case unsupported(String)
    }

    let scene = SceneState()
    let snapshotMode: Bool
    let calendar: Calendar

    private(set) var history: UsageHistory
    private(set) var access: Access
    private(set) var now: Date
    private(set) var today: Date
    private(set) var selectedDay: Date
    private(set) var timeline: DayTimeline
    private(set) var yesterdayTimeline: DayTimeline
    private(set) var slots: SlotMap
    private(set) var starDays: [DayStar]
    private(set) var isReplaying = false
    var showAccessPanel: Bool
    var hoveredStarDate: Date?

    private var usesDefaultView = true
    private var hasDoneLaunchSweep = false
    private var started = false
    private var loadGeneration = 0
    private var rebuildGeneration = 0
    private var sweepTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private let presence: PresenceWatcher?
    private var liveBundleID: String?
    private var liveSince: Date?
    private var liveSessions: [Session] = []
    /// Why live tracking is paused. Waking a locked Mac clears one reason, not the other.
    private enum Away { case asleep, displayOff, locked, switchedUser }
    private var away: Set<Away> = []
    private var suspended: Bool { !away.isEmpty }

    // MARK: Init

    init(calendar: Calendar = .current) {
        self.calendar = calendar
        self.snapshotMode = false
        self.presence = PresenceWatcher()
        let current = Date()
        self.now = current
        let todayStart = calendar.startOfDay(for: current)
        self.today = todayStart
        self.selectedDay = todayStart
        // Nothing is shown until the first read: the sample must never flash before real days.
        let empty = UsageHistory(sessions: [], isSample: false)
        self.history = empty
        self.access = .loading
        self.slots = SlotMap(history: empty)
        self.timeline = DayTimeline(day: todayStart, history: empty, calendar: calendar)
        let reflectionDay = calendar.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart
        self.yesterdayTimeline = DayTimeline(day: reflectionDay, history: empty, calendar: calendar)
        self.starDays = []
        self.showAccessPanel = false
    }

    /// Synchronous, sample-only model for `--snapshot`.
    init(snapshotAt current: Date, dayOffset: Int = 0, calendar: Calendar = .current, showAccessPanel: Bool = false) {
        self.calendar = calendar
        self.snapshotMode = true
        self.presence = nil
        self.now = current
        let todayStart = calendar.startOfDay(for: current)
        self.today = todayStart
        let offset = max(0, min(27, dayOffset))
        let selected = calendar.date(byAdding: .day, value: -offset, to: todayStart) ?? todayStart
        self.selectedDay = selected
        let sample = SampleHistory.make(now: current, calendar: calendar)
        self.history = sample
        self.access = showAccessPanel ? .needed : .granted
        self.showAccessPanel = showAccessPanel
        let build = Self.build(history: sample, selectedDay: selected, today: todayStart, calendar: calendar)
        self.slots = build.slots
        self.timeline = build.timeline
        self.yesterdayTimeline = build.reflection
        self.starDays = build.stars
        scene.today = build.todayData
        scene.yesterday = build.reflectionData
        scene.litUntil = litLimit
        hasDoneLaunchSweep = true
        applyDefaultView()
    }

    // MARK: Derived

    var isSample: Bool { history.isSample }
    var hasRealData: Bool { access == .granted && !history.isSample }

    /// Minutes after local midnight that have happened so far on the selected day.
    var litLimit: Double {
        if selectedDay == today {
            return min(1440, max(0, now.timeIntervalSince(selectedDay) / 60))
        }
        return 1440
    }

    var selectedDateLabel: String {
        if selectedDay == today { return "Today" }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        if let yesterday, calendar.isDate(selectedDay, inSameDayAs: yesterday) { return "Yesterday" }
        let days = calendar.dateComponents([.day], from: selectedDay, to: today).day ?? 0
        return "\(days) days ago"
    }

    var reflectionLabel: String {
        if selectedDay == today { return "yesterday" }
        let reflectionDay = calendar.date(byAdding: .day, value: -1, to: selectedDay) ?? selectedDay
        return Formatting.weekday(reflectionDay)
    }

    var summarySentence: String {
        let day = timeline
        guard !day.sessions.isEmpty else { return "No screen time recorded this day." }
        let total = Formatting.duration(day.total)
        if let longest = day.longestStretch {
            let name = AppIdentity.shared.name(for: longest.bundleID)
            let start = Formatting.time(longest.start, calendar: calendar)
            return "\(total) on screen. Longest stretch \(Formatting.duration(longest.seconds)) in \(name), from \(start)."
        }
        return "\(total) on screen."
    }

    var switchesSentence: String {
        let count = timeline.switches
        if count == 0 { return "No switches between apps" }
        return "\(count) \(count == 1 ? "switch" : "switches") between apps"
    }

    var leftOpenSentence: String? {
        guard timeline.leftOpenTotal >= 60 else { return nil }
        return "\(Formatting.duration(timeline.leftOpenTotal)) left open, not counted"
    }

    var accessibilitySummary: String {
        var parts: [String] = []
        if isSample { parts.append("Sample day.") }
        parts.append("\(Formatting.dateLong(selectedDay)).")
        if timeline.sessions.isEmpty {
            parts.append("No screen time recorded.")
        } else {
            parts.append("\(Formatting.duration(timeline.total)) on screen.")
            if let longest = timeline.longestStretch {
                let name = AppIdentity.shared.name(for: longest.bundleID)
                let start = Formatting.time(longest.start, calendar: calendar)
                parts.append("Longest stretch \(Formatting.duration(longest.seconds)) in \(name), from \(start).")
            }
            parts.append(switchesSentence + ".")
        }
        if let leftOpenSentence { parts.append(leftOpenSentence + ".") }
        return parts.joined(separator: " ")
    }

    // MARK: Menu bar

    var mergedSessions: [Session] { mergedHistory().sessions }

    var currentRunStart: Date? {
        guard hasRealData else { return nil }
        return ScreenRest.currentRunStart(sessions: mergedSessions, now: now)
    }

    var menuBarRunText: String? {
        guard let start = currentRunStart else { return nil }
        return Formatting.duration(now.timeIntervalSince(start))
    }

    var frontmostBundleID: String? {
        liveBundleID ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    var todayTotal: TimeInterval {
        if selectedDay == today { return timeline.total }
        let interval = calendar.dateInterval(of: .day, for: today)
        guard let interval else { return 0 }
        var total: TimeInterval = 0
        for session in mergedSessions {
            if session.start >= interval.end { break }
            let start = max(session.start, interval.start)
            let end = min(session.end, interval.end)
            if end > start { total += end.timeIntervalSince(start) }
        }
        return total
    }

    // MARK: Lifecycle

    func start() {
        guard !started, !snapshotMode else { return }
        started = true
        scene.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        installObservers()
        liveBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        liveSince = Date()
        Task { await refresh() }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self, !Task.isCancelled else { return }
                await self.refresh()
            }
        }
    }

    private func installObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            Task { @MainActor in self?.appActivated(bundleID) }
        })
        let pauses: [(Notification.Name, Notification.Name, Away)] = [
            (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, .asleep),
            (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, .displayOff),
            (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification, .switchedUser),
        ]
        for (leave, comeBack, reason) in pauses {
            observers.append(workspace.addObserver(forName: leave, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.leaveScreen(reason) }
            })
            observers.append(workspace.addObserver(forName: comeBack, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.returnToScreen(reason) }
            })
        }
        observers.append(workspace.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateReduceMotion() }
        })
        let distributed = DistributedNotificationCenter.default()
        observers.append(distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.leaveScreen(.locked) }
        })
        observers.append(distributed.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.returnToScreen(.locked) }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        })
    }

    private func updateReduceMotion() {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        scene.reduceMotion = reduce
        if reduce, isReplaying {
            cancelSweep()
            scene.litUntil = litLimit
        }
    }

    private func closeLiveSession(at date: Date) {
        if let bundleID = liveBundleID, let since = liveSince, date > since {
            liveSessions.append(Session(bundleID: bundleID, start: since, end: date))
        }
    }

    private func appActivated(_ bundleID: String?) {
        guard hasRealData, !suspended else { return }
        now = max(now, Date())
        if bundleID == liveBundleID { return }
        closeLiveSession(at: now)
        liveBundleID = bundleID
        liveSince = now
        scheduleRebuild()
    }

    private func leaveScreen(_ reason: Away) {
        now = max(now, Date())
        if !suspended { closeLiveSession(at: now) }
        away.insert(reason)
        liveBundleID = nil
        liveSince = nil
        scheduleRebuild()
    }

    private func returnToScreen(_ reason: Away) {
        guard away.remove(reason) != nil, !suspended else { return }
        now = max(now, Date())
        liveBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        liveSince = now
        scheduleRebuild()
    }

    func refresh() async {
        guard !snapshotMode else { return }
        now = max(now, Date())
        presence?.look(now: now)
        let todayStart = calendar.startOfDay(for: now)
        if today != todayStart {
            let wasToday = selectedDay == today
            today = todayStart
            if wasToday {
                selectedDay = todayStart
                usesDefaultView = true
            }
        }
        loadGeneration += 1
        let generation = loadGeneration
        let calendar = self.calendar
        let result: Result<UsageHistory, Error> = await Task.detached(priority: .userInitiated) {
            Result { try ScreenTimeStore.load(paths: .standard, calendar: calendar) }
        }.value
        guard generation == loadGeneration else { return }
        apply(result)
    }

    private func apply(_ result: Result<UsageHistory, Error>) {
        switch result {
        case .success(let loaded):
            let previous = access
            access = .granted
            history = loaded
            let storedEnd = loaded.sessions.last?.end ?? .distantPast
            liveSessions.removeAll { $0.end <= storedEnd }
            if previous != .granted {
                showAccessPanel = false
                liveSessions.removeAll()
                liveBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                liveSince = now
                // Real days open on today, with the same unveiling as a launch.
                cancelSweep()
                selectedDay = today
                usesDefaultView = true
                scene.selection = nil
                hasDoneLaunchSweep = false
            }
            updateRetryLoop()
            scheduleRebuild()
        case .failure(let error):
            let previous = access
            let newAccess = Self.access(for: error)
            access = newAccess
            if !history.isSample {
                history = SampleHistory.make(now: now, calendar: calendar)
                selectedDay = fullestRecentDay()
                usesDefaultView = true
            }
            if previous == .loading || previous == .granted || newAccess != .needed {
                showAccessPanel = true
            }
            updateRetryLoop()
            scheduleRebuild()
        }
    }

    /// The sample opens on a day with something to see, even just after midnight or at the weekend.
    private func fullestRecentDay() -> Date {
        let recent = Self.makeStars(history: history, today: today, calendar: calendar).suffix(7)
        return recent.max { $0.total < $1.total }?.date ?? today
    }

    private static func access(for error: Error) -> Access {
        if let screenTimeError = error as? ScreenTimeError {
            switch screenTimeError {
            case .needsFullDiskAccess: return .needed
            case .noUsage: return .noUsage
            case .unsupported(let reason): return .unsupported(reason)
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == Int(EPERM) || nsError.code == Int(EACCES) {
            return .needed
        }
        return .unsupported(error.localizedDescription)
    }

    private func updateRetryLoop() {
        if showAccessPanel, access == .needed {
            guard retryTask == nil else { return }
            retryTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    guard let self, !Task.isCancelled else { return }
                    guard self.showAccessPanel, self.access == .needed else { break }
                    await self.refresh()
                }
                self?.retryTask = nil
            }
        } else {
            retryTask?.cancel()
            retryTask = nil
        }
    }

    func dismissAccessPanel() {
        showAccessPanel = false
        updateRetryLoop()
    }

    func openAccessPanel() {
        showAccessPanel = true
        updateRetryLoop()
        Task { await refresh() }
    }

    func reloadNow() {
        Task { await refresh() }
    }

    // MARK: Live session merge

    private func mergedHistory() -> UsageHistory {
        guard access == .granted, !history.isSample else { return history }
        var sessions = history.sessions
        var lastEnd = sessions.last?.end ?? .distantPast
        var pending = liveSessions
        if !suspended, let bundleID = liveBundleID, let since = liveSince, now > since {
            pending.append(Session(bundleID: bundleID, start: since, end: now))
        }
        for session in pending.sorted(by: { $0.start < $1.start }) {
            let start = max(session.start, lastEnd)
            if session.end > start {
                sessions.append(Session(bundleID: session.bundleID, start: start, end: session.end))
                lastEnd = session.end
            }
        }
        return UsageHistory(sessions: sessions, isSample: false)
            .separatingLeftOpen(presence?.log ?? PresenceLog())
    }

    // MARK: Build

    nonisolated static func build(history: UsageHistory, selectedDay: Date, today: Date, calendar: Calendar) -> DayBuild {
        let slots = SlotMap(history: history)
        let timeline = DayTimeline(day: selectedDay, history: history, calendar: calendar)
        let reflectionDay = calendar.date(byAdding: .day, value: -1, to: selectedDay) ?? selectedDay
        let reflection = DayTimeline(day: reflectionDay, history: history, calendar: calendar)
        let todayData = SceneData(day: timeline, slots: slots)
        let reflectionData = SceneData(day: reflection, slots: slots)
        let stars = makeStars(history: history, today: today, calendar: calendar)
        return DayBuild(
            timeline: timeline,
            reflection: reflection,
            slots: slots,
            todayData: todayData,
            reflectionData: reflectionData,
            stars: stars
        )
    }

    nonisolated static func makeStars(history: UsageHistory, today: Date, calendar: Calendar) -> [DayStar] {
        let sessions = history.sessions
        var stars: [DayStar] = []
        for offset in stride(from: 27, through: 0, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today),
                  let interval = calendar.dateInterval(of: .day, for: day) else { continue }
            var total: TimeInterval = 0
            for session in sessions {
                if session.start >= interval.end { break }
                let start = max(session.start, interval.start)
                let end = min(session.end, interval.end)
                if end > start { total += end.timeIntervalSince(start) }
            }
            stars.append(DayStar(date: interval.start, total: total))
        }
        return stars
    }

    private func scheduleRebuild() {
        guard !snapshotMode else { return }
        rebuildGeneration += 1
        let generation = rebuildGeneration
        let history = mergedHistory()
        let selected = selectedDay
        let todayStart = today
        let calendar = self.calendar
        Task.detached(priority: .userInitiated) {
            let build = DayModel.build(history: history, selectedDay: selected, today: todayStart, calendar: calendar)
            await MainActor.run {
                guard generation == self.rebuildGeneration else { return }
                self.applyBuild(build)
            }
        }
    }

    private func applyBuild(_ build: DayBuild) {
        timeline = build.timeline
        yesterdayTimeline = build.reflection
        slots = build.slots
        starDays = build.stars
        scene.today = build.todayData
        scene.yesterday = build.reflectionData
        if usesDefaultView { applyDefaultView() }
        guard !isReplaying, sweepTask == nil else { return }
        let target = litLimit
        if !hasDoneLaunchSweep {
            hasDoneLaunchSweep = true
            sweep(to: target, duration: 2.4, replay: false)
        } else {
            scene.litUntil = target
        }
    }

    // MARK: Day navigation

    func selectDay(_ date: Date) {
        let oldest = calendar.date(byAdding: .day, value: -27, to: today) ?? today
        var day = calendar.startOfDay(for: date)
        if day > today { day = today }
        if day < oldest { day = oldest }
        guard day != selectedDay else { return }
        cancelSweep()
        hasDoneLaunchSweep = true
        selectedDay = day
        usesDefaultView = true
        scene.selection = nil
        scene.hoverMinute = nil
        scene.litUntil = litLimit
        if snapshotMode {
            let build = Self.build(history: history, selectedDay: selectedDay, today: today, calendar: calendar)
            applyBuild(build)
        } else {
            scheduleRebuild()
        }
    }

    func changeDay(_ delta: Int) {
        guard let day = calendar.date(byAdding: .day, value: delta, to: selectedDay) else { return }
        selectDay(day)
    }

    func goToday() {
        selectDay(today)
    }

    func clearSelection() {
        scene.selection = nil
    }

    // MARK: View range

    nonisolated static func defaultViewRange(for timeline: DayTimeline, isToday: Bool, nowMinute: Double) -> (Double, Double) {
        var start: Double
        var end: Double
        if let first = timeline.sessions.first, let last = timeline.sessions.last {
            start = timeline.minute(of: first.start) - 30
            end = timeline.minute(of: last.end) + 30
        } else {
            let anchor = isToday ? nowMinute : 12 * 60
            start = anchor - 30
            end = anchor + 30
        }
        if isToday { end = max(end, nowMinute + 30) }
        if end - start < 480 {
            let middle = (start + end) / 2
            start = middle - 240
            end = middle + 240
        }
        if start < 0 {
            end += -start
            start = 0
        }
        if end > 1440 {
            start -= end - 1440
            end = 1440
        }
        start = max(0, start)
        end = min(1440, end)
        if isToday { end = min(1440, max(end, nowMinute + 30)) }
        if end <= start { end = min(1440, start + 1) }
        return (start, end)
    }

    private func applyDefaultView() {
        let range = Self.defaultViewRange(
            for: timeline,
            isToday: selectedDay == today,
            nowMinute: litLimit
        )
        scene.viewStart = range.0
        scene.viewEnd = range.1
    }

    func resetView() {
        usesDefaultView = true
        applyDefaultView()
    }

    func zoom(aroundUnitX unitX: Double, factor: Double) {
        let span = scene.viewEnd - scene.viewStart
        guard span > 0, factor > 0 else { return }
        let unit = min(1, max(0, unitX))
        let newSpan = min(1440, max(30, span / factor))
        let anchor = scene.viewStart + unit * span
        var start = anchor - unit * newSpan
        start = min(max(0, start), 1440 - newSpan)
        scene.viewStart = start
        scene.viewEnd = start + newSpan
        usesDefaultView = false
    }

    func pan(deltaUnits: Double) {
        let span = scene.viewEnd - scene.viewStart
        guard span > 0 else { return }
        let deltaMinutes = -deltaUnits * span
        let start = min(max(0, scene.viewStart + deltaMinutes), 1440 - span)
        scene.viewStart = start
        scene.viewEnd = start + span
        usesDefaultView = false
    }

    func zoomToSelection() {
        guard let selection = scene.selection else { return }
        var low = selection.lowerBound
        var high = selection.upperBound
        if high - low < 30 {
            let middle = (low + high) / 2
            low = middle - 15
            high = middle + 15
        }
        if low < 0 {
            high = min(1440, high - low)
            low = 0
        }
        if high > 1440 {
            low = max(0, low - (high - 1440))
            high = 1440
        }
        scene.viewStart = low
        scene.viewEnd = high
        scene.selection = nil
        scene.hoverMinute = nil
        usesDefaultView = false
    }

    // MARK: Pointer helpers

    func minute(forUnitX unitX: Double) -> Double {
        let unit = min(1, max(0, unitX))
        return scene.viewStart + unit * (scene.viewEnd - scene.viewStart)
    }

    func isHoverAllowed(minute: Double) -> Bool {
        minute >= 0 && minute <= 1440 && minute <= litLimit
    }

    func hoverInfo(at minute: Double) -> HoverInfo {
        let date = timeline.date(atMinute: minute)
        guard let session = timeline.session(at: date) else {
            return timeline.leftOpenSession(at: date).map(HoverInfo.leftOpen) ?? .away
        }
        let stretch = timeline.stretches.first { $0.start <= date && date < $0.end }
            ?? Stretch(bundleID: session.bundleID, start: session.start, end: session.end)
        return .app(session, stretch)
    }

    // MARK: Replay and launch sweep

    func replayDay() {
        guard !snapshotMode else { return }
        sweep(to: litLimit, duration: 16, replay: true)
    }

    private func cancelSweep() {
        sweepTask?.cancel()
        sweepTask = nil
        isReplaying = false
    }

    private func sweep(to target: Double, duration: Double, replay: Bool) {
        sweepTask?.cancel()
        sweepTask = nil
        if scene.reduceMotion {
            scene.litUntil = target
            isReplaying = false
            return
        }
        isReplaying = replay
        sweepTask = Task { [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            while !Task.isCancelled {
                let elapsed = start.duration(to: clock.now)
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                let progress = min(1, max(0, seconds / duration))
                guard let self else { return }
                self.scene.litUntil = target * progress
                if progress >= 1 { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard !Task.isCancelled, let self else { return }
            self.scene.litUntil = target
            if replay { self.isReplaying = false }
            self.sweepTask = nil
        }
    }
}
