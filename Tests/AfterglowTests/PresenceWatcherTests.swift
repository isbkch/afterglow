import AfterglowCore
import AppKit
import Testing
@testable import Afterglow

@MainActor
struct PresenceWatcherTests {
    @Test func keepAwakeToolsDoNotCountAsWatching() {
        #expect(PresenceWatcher.isKeepAwakeTool(name: "Amphetamine", policy: .regular))
        #expect(PresenceWatcher.isKeepAwakeTool(name: "caffeinate", policy: nil))
        #expect(PresenceWatcher.isKeepAwakeTool(name: "Some menu bar tool", policy: .accessory))
        #expect(!PresenceWatcher.isKeepAwakeTool(name: "QuickTime Player", policy: .regular))
        #expect(!PresenceWatcher.isKeepAwakeTool(name: "com.apple.WebKit.GPU", policy: nil))
    }

    @Test func onlyActiveDisplayAssertionsCount() {
        #expect(PresenceWatcher.holdsDisplay(["AssertType": "PreventUserIdleDisplaySleep", "AssertLevel": 255]))
        #expect(!PresenceWatcher.holdsDisplay(["AssertType": "PreventUserIdleDisplaySleep", "AssertLevel": 0]))
        #expect(!PresenceWatcher.holdsDisplay(["AssertType": "PreventUserIdleSystemSleep", "AssertLevel": 255]))
    }

    @Test func awayTimesSurviveARelaunchAndADamagedFile() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "afterglow-\(UUID().uuidString)/presence.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let watcher = PresenceWatcher(file: file)
        watcher.look(now: Date())
        watcher.look(now: Date().addingTimeInterval(60))
        #expect(watcher.log.watched.count == 1)
        #expect(PresenceWatcher(file: file).log == watcher.log)
        try Data("not json".utf8).write(to: file)
        #expect(PresenceWatcher(file: file).log == PresenceLog())
    }
}
