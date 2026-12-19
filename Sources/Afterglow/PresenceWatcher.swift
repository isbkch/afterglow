import AfterglowCore
import AppKit
import Foundation
import IOKit.pwr_mgt

/// Notices whether someone is at the Mac, and remembers it across launches.
@MainActor
final class PresenceWatcher {
    private(set) var log: PresenceLog
    private let file: URL

    nonisolated static var standardFile: URL {
        URL.applicationSupportDirectory.appending(path: "Afterglow/presence.json")
    }

    init(file: URL = PresenceWatcher.standardFile) {
        self.file = file
        // A missing or damaged file only means starting to watch again.
        log = (try? JSONDecoder().decode(PresenceLog.self, from: Data(contentsOf: file))) ?? PresenceLog()
    }

    func look(now: Date) {
        // Any input. The hardware-only state is not used: it can report hours while someone is typing.
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        log.record(now: now, lastInput: now.addingTimeInterval(-max(0, idle)), isPlaying: Self.isPlaying())
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(log).write(to: file, options: .atomic)
        } catch {
            NSLog("Afterglow could not save away times: \(error.localizedDescription)")
        }
    }

    /// Players and calls hold the display awake. So do keep-awake tools, which say nothing about
    /// whether anyone is watching.
    private static func isPlaying() -> Bool {
        var reply: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&reply) == kIOReturnSuccess,
              let holders = reply?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
        return holders.contains { pid, assertions in
            assertions.contains { assertion in
                holdsDisplay(assertion) && !isKeepAwakeTool(
                    name: assertion["Process Name"] as? String ?? "",
                    policy: NSRunningApplication(processIdentifier: pid.int32Value)?.activationPolicy)
            }
        }
    }

    static func holdsDisplay(_ assertion: [String: Any]) -> Bool {
        let type = assertion[kIOPMAssertionTypeKey] as? String
        let level = assertion[kIOPMAssertionLevelKey] as? Int ?? 0
        return level != 0 && (type == kIOPMAssertPreventUserIdleDisplaySleep || type == "NoDisplaySleepAssertion")
    }

    static func isKeepAwakeTool(name: String, policy: NSApplication.ActivationPolicy?) -> Bool {
        // Most live only in the menu bar. The rest can also sit in the Dock, or are commands.
        policy == .accessory || ["amphetamine", "caffeinate", "caffeine", "keepingyouawake", "lungo", "theine"].contains(name.lowercased())
    }
}
