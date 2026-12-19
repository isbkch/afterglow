import AppKit
import SwiftUI
import Testing
@testable import Afterglow

/// Sends real mouse events through the real screen, so a view that swallows clicks fails here.
@MainActor @Suite(.serialized)
struct PointerTests {
    private let size = CGSize(width: 1440, height: 900)

    private func host(access: Bool) -> (DayModel, NSWindow) {
        _ = NSApplication.shared
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        let model = DayModel(snapshotAt: noon, dayOffset: 2, showAccessPanel: access)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SceneScreen(model: model).frame(width: size.width, height: size.height))
        // AppKit drops mouse events for windows that are not on screen: order it in, unseen.
        window.alphaValue = 0
        window.setFrameOrigin(CGPoint(x: -6000, y: 0))
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
        wait { window.isVisible }
        return (model, window)
    }

    /// Runs the main loop until the condition holds, or gives up after two seconds.
    @discardableResult
    private func wait(until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return condition()
    }

    /// Points use the screen's own top-left origin.
    private func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, to window: NSWindow) {
        let event = NSEvent.mouseEvent(
            with: type, location: CGPoint(x: x, y: size.height - y), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        window.sendEvent(event)
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }

    private func click(_ x: CGFloat, _ y: CGFloat, in window: NSWindow) {
        send(.leftMouseDown, x, y, to: window)
        send(.leftMouseUp, x, y, to: window)
    }

    @Test func draggingTheSkySelectsARangeAndAClickClearsIt() throws {
        let (model, window) = host(access: false)
        send(.leftMouseDown, 400, 430, to: window)
        send(.leftMouseDragged, 520, 430, to: window)
        send(.leftMouseDragged, 700, 430, to: window)
        send(.leftMouseUp, 700, 430, to: window)
        wait { model.scene.selection != nil }
        let selection = try #require(model.scene.selection)
        #expect(selection.lowerBound == model.minute(forUnitX: 400 / 1440).rounded())
        #expect(selection.upperBound == model.minute(forUnitX: 700 / 1440).rounded())
        #expect(model.timeline.usage(in: DateInterval(
            start: model.timeline.date(atMinute: selection.lowerBound),
            end: model.timeline.date(atMinute: selection.upperBound))).isEmpty == false)

        click(1100, 250, in: window)
        #expect(wait { model.scene.selection == nil })
    }

    @Test func accessPanelCanBeDismissedAndReopened() {
        let (model, window) = host(access: true)
        #expect(model.showAccessPanel)
        click(604, 544, in: window) // "Keep exploring the sample"
        #expect(wait { !model.showAccessPanel })
        click(170, 46, in: window) // "Connect Screen Time"
        #expect(wait { model.showAccessPanel })
    }

    @Test func clickingAnAppIsolatesItsLight() {
        let (model, window) = host(access: false)
        click(90, 865, in: window)
        let slot = model.slots.slot(for: model.timeline.apps[0].bundleID)
        #expect(wait { model.scene.isolatedSlot == slot })
        click(90, 865, in: window)
        #expect(wait { model.scene.isolatedSlot == nil })
    }
}
