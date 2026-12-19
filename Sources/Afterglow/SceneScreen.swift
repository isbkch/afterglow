import AppKit
import AfterglowCore
import SwiftUI

struct SceneScreen: View {
    let model: DayModel

    var body: some View {
        ZStack {
            SceneView(state: model.scene)
                .ignoresSafeArea()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.accessibilitySummary)
            InteractionLayer(model: model)
                .ignoresSafeArea()
            // Same full-window space as the scene, or the hours drift off the horizon.
            SceneOverlay(model: model)
                .ignoresSafeArea()
        }
        .background(Color.black)
        .frame(minWidth: 980, minHeight: 640)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .background(WindowConfigurator())
        .onAppear { model.start() }
    }
}

/// Everything drawn above the scene. Kept apart from `SceneView` so `ImageRenderer` can render it.
struct SceneOverlay: View {
    let model: DayModel

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            // Until the first read there is only the empty sky.
            if model.access != .loading { ZStack {
                HeaderView(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.leading, 28)
                    .padding(.top, 34)

                ReflectionView(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.leading, 28)
                    .offset(y: size.height * SceneState.horizon + 38)
                    .allowsHitTesting(false)

                TimeAxis(model: model, size: size)
                    .allowsHitTesting(false)

                DayStars(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 28)
                    .padding(.trailing, 28)

                AppLegend(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 22)

                HoverTooltip(model: model, size: size)
                    .allowsHitTesting(false)

                RangeCard(model: model, size: size)

                if model.showAccessPanel {
                    AccessPanel(model: model, size: size)
                }
            } }
        }
    }
}

private struct HeaderView: View {
    let model: DayModel

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if model.isSample {
                HStack(spacing: 12) {
                    Text("Sample day")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SceneStyle.primary)
                        .sceneTextShadow()
                    if model.access != .granted && !model.showAccessPanel {
                        Button("Connect Screen Time") { model.openAccessPanel() }
                            .buttonStyle(SubtleButtonStyle(compact: true))
                            .accessibilityLabel("Connect Screen Time")
                    }
                }
                .padding(.bottom, 4)
            }
            Text(Formatting.dateLong(model.selectedDay))
                .font(.system(size: 32, weight: .medium))
                .fontWidth(.expanded)
                .foregroundStyle(SceneStyle.primary)
                .sceneTextShadow()
            Text(model.selectedDateLabel)
                .font(.system(size: 13))
                .foregroundStyle(SceneStyle.secondary)
                .sceneTextShadow()
            Text(model.summarySentence)
                .font(.system(size: 15))
                .foregroundStyle(SceneStyle.primary)
                .sceneTextShadow()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            Text(model.switchesSentence)
                .font(.system(size: 13))
                .foregroundStyle(SceneStyle.secondary)
                .sceneTextShadow()
            if let leftOpen = model.leftOpenSentence {
                Text(leftOpen)
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(SceneStyle.secondary)
                    .sceneTextShadow()
            }
        }
        .frame(maxWidth: 500, alignment: .leading)
    }
}

private struct ReflectionView: View {
    let model: DayModel

    var body: some View {
        Text("Reflection: \(model.reflectionLabel), \(Formatting.duration(model.yesterdayTimeline.total))")
            .font(.system(size: 13))
            .monospacedDigit()
            .foregroundStyle(SceneStyle.secondary)
            .sceneTextShadow()
    }
}

struct HoverTooltip: View {
    let model: DayModel
    let size: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            if model.scene.selection == nil,
               let minute = model.scene.hoverMinute,
               let pointer = model.scene.pointer {
                let info = model.hoverInfo(at: minute)
                content(for: info)
                    .frame(width: 240, alignment: .leading)
                    .offset(x: position(pointer: pointer).x, y: position(pointer: pointer).y)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    @ViewBuilder
    private func content(for info: HoverInfo) -> some View {
        switch info {
        case .app(let session, let stretch):
            moment(session, note: "\(Formatting.duration(stretch.seconds)) stretch")
        case .leftOpen(let session):
            moment(session, note: "Left open, not counted")
        case .away:
            Text("Away from the screen")
                .font(.system(size: 13))
                .foregroundStyle(SceneStyle.primary)
                .sceneTextShadow()
        }
    }

    private func moment(_ session: Session, note: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(nsImage: AppIdentity.shared.icon(for: session.bundleID))
                .resizable()
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(AppIdentity.shared.name(for: session.bundleID))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SceneStyle.primary)
                Text("\(Formatting.time(session.start, calendar: model.calendar)) to \(Formatting.time(session.end, calendar: model.calendar))")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(SceneStyle.secondary)
                Text(note)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(SceneStyle.secondary)
            }
        }
        .sceneTextShadow()
    }

    private func position(pointer: CGPoint) -> CGPoint {
        let px = pointer.x * size.width
        let py = pointer.y * size.height
        let x = min(max(px + 16, 12), max(12, size.width - 252))
        let y = min(max(py - 100, 12), max(12, size.height - 120))
        return CGPoint(x: x, y: y)
    }
}

struct RangeCard: View {
    let model: DayModel
    let size: CGSize
    @State private var copied = false

    private var cardWidth: CGFloat { 280 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let selection = model.scene.selection {
                let start = model.timeline.date(atMinute: selection.lowerBound)
                let end = model.timeline.date(atMinute: selection.upperBound)
                let interval = DateInterval(start: start, end: end)
                let usage = model.timeline.usage(in: interval)
                let total = usage.reduce(0) { $0 + $1.seconds }
                let top = Array(usage.prefix(5))
                let rangeLabel = "\(Formatting.time(start, calendar: model.calendar)) to \(Formatting.time(end, calendar: model.calendar))"
                card(rangeLabel: rangeLabel, total: total, top: top, usage: usage, interval: interval)
                    .frame(width: cardWidth, alignment: .leading)
                    .glassPanel(cornerRadius: 16)
                    .shadow(color: .black.opacity(0.35), radius: 18, x: 0, y: 6)
                    .offset(x: cardPosition().x, y: cardPosition().y)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private func card(rangeLabel: String, total: TimeInterval, top: [AppUsage], usage: [AppUsage], interval: DateInterval) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(rangeLabel)
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(SceneStyle.primary)
                Spacer(minLength: 8)
                Text(Formatting.duration(total))
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(SceneStyle.primary)
            }
            if top.isEmpty {
                Text("Away from the screen")
                    .font(.system(size: 12))
                    .foregroundStyle(SceneStyle.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(top) { app in
                        HStack(spacing: 8) {
                            Image(nsImage: AppIdentity.shared.icon(for: app.bundleID))
                                .resizable()
                                .frame(width: 16, height: 16)
                            Text(AppIdentity.shared.name(for: app.bundleID))
                                .font(.system(size: 12))
                                .foregroundStyle(SceneStyle.primary)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(Formatting.duration(app.seconds))
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(SceneStyle.secondary)
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                Button(copied ? "Copied" : "Copy") {
                    copy(usage: usage, interval: interval, total: total)
                }
                .buttonStyle(SubtleButtonStyle(compact: true))
                .accessibilityLabel(copied ? "Copied breakdown" : "Copy breakdown")
                Button("Zoom") { model.zoomToSelection() }
                    .buttonStyle(SubtleButtonStyle(compact: true))
                    .accessibilityLabel("Zoom to selected range")
                Spacer(minLength: 0)
            }
        }
        .padding(14)
    }

    private func cardPosition() -> CGPoint {
        let pointer = model.scene.pointer
        let px = (pointer?.x ?? 0.5) * size.width
        let py = (pointer?.y ?? 0.4) * size.height
        let estimatedHeight: CGFloat = 210
        let x = min(max(px - cardWidth / 2, 12), max(12, size.width - cardWidth - 12))
        let y = min(max(py - estimatedHeight - 24, 12), max(12, size.height - estimatedHeight - 12))
        return CGPoint(x: x, y: y)
    }

    private func copy(usage: [AppUsage], interval: DateInterval, total: TimeInterval) {
        let text = Formatting.copyText(
            date: model.selectedDay,
            interval: interval,
            total: total,
            usage: usage,
            calendar: model.calendar
        ) { bundleID in
            AppIdentity.shared.name(for: bundleID)
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            await MainActor.run { copied = false }
        }
    }
}

// MARK: Window

private struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowConfigView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class WindowConfigView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = .black
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 980, height: 640)
        window.acceptsMouseMovedEvents = true
        window.collectionBehavior.insert(.fullScreenPrimary)
    }
}

// MARK: Interaction

struct InteractionLayer: NSViewRepresentable {
    let model: DayModel

    func makeNSView(context: Context) -> PointerView {
        let view = PointerView()
        view.model = model
        return view
    }

    func updateNSView(_ nsView: PointerView, context: Context) {
        nsView.model = model
    }
}

final class PointerView: NSView {
    weak var model: DayModel?
    private var trackingArea: NSTrackingArea?
    private var dragStartPoint: NSPoint?
    private var dragStartMinute: Double?
    private var isDragging = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        window?.makeFirstResponder(self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        updatePointer(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        updatePointer(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        guard let model else { return }
        model.scene.pointer = nil
        model.scene.hoverMinute = nil
    }

    private func updatePointer(at point: NSPoint) {
        guard let model, bounds.width > 0, bounds.height > 0 else { return }
        let unitX = min(1, max(0, point.x / bounds.width))
        let unitY = min(1, max(0, point.y / bounds.height))
        let scene = model.scene
        scene.pointer = CGPoint(x: unitX, y: unitY)
        if scene.selection == nil {
            let minute = model.minute(forUnitX: unitX)
            scene.hoverMinute = model.isHoverAllowed(minute: minute) ? minute : nil
        } else {
            scene.hoverMinute = nil
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let model else { return }
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 {
            dragStartPoint = nil
            dragStartMinute = nil
            isDragging = false
            model.resetView()
            return
        }
        dragStartPoint = point
        let unitX = bounds.width > 0 ? min(1, max(0, point.x / bounds.width)) : 0
        dragStartMinute = model.minute(forUnitX: unitX)
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let model, let startPoint = dragStartPoint, let startMinute = dragStartMinute else { return }
        let point = convert(event.locationInWindow, from: nil)
        let distance = hypot(point.x - startPoint.x, point.y - startPoint.y)
        if !isDragging, distance > 4 { isDragging = true }
        guard isDragging else { return }
        updatePointer(at: point)
        let unitX = bounds.width > 0 ? min(1, max(0, point.x / bounds.width)) : 0
        let current = model.minute(forUnitX: unitX)
        let snappedStart = min(startMinute, current).rounded()
        let snappedEnd = max(startMinute, current).rounded()
        let low = max(0, snappedStart)
        let high = min(model.litLimit, snappedEnd)
        if high > low {
            model.scene.selection = low...high
        } else {
            model.scene.selection = nil
        }
        model.scene.hoverMinute = nil
    }

    override func mouseUp(with event: NSEvent) {
        guard let model else { return }
        let wasDragging = isDragging
        dragStartPoint = nil
        dragStartMinute = nil
        isDragging = false
        if !wasDragging {
            model.clearSelection()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let model else { return }
        let point = convert(event.locationInWindow, from: nil)
        let unitX = bounds.width > 0 ? min(1, max(0, point.x / bounds.width)) : 0.5
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let precise = event.hasPreciseScrollingDeltas
        if abs(dy) >= abs(dx) {
            let scale = precise ? 0.01 : 0.08
            let factor = exp(dy * scale)
            model.zoom(aroundUnitX: Double(unitX), factor: Double(factor))
        } else {
            let points = precise ? Double(dx) : Double(dx) * 12
            model.pan(deltaUnits: points / Double(max(1, bounds.width)))
        }
    }

    override func magnify(with event: NSEvent) {
        guard let model else { return }
        let point = convert(event.locationInWindow, from: nil)
        let unitX = bounds.width > 0 ? min(1, max(0, point.x / bounds.width)) : 0.5
        model.zoom(aroundUnitX: Double(unitX), factor: Double(max(0.1, 1 + event.magnification)))
    }

    override func keyDown(with event: NSEvent) {
        guard let model else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 53:
            model.clearSelection()
        case 49:
            model.replayDay()
        case 123:
            model.changeDay(-1)
        case 124:
            model.changeDay(1)
        default:
            super.keyDown(with: event)
        }
    }
}

// MARK: Glass and button styles

private struct FlatGlassKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var afterglowFlatGlass: Bool {
        get { self[FlatGlassKey.self] }
        set { self[FlatGlassKey.self] = newValue }
    }
}

struct GlassBackground: ViewModifier {
    var cornerRadius: CGFloat = 20
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.afterglowFlatGlass) private var flatGlass

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if flatGlass || reduceTransparency {
            content.background(Color(white: 0.08).opacity(0.94), in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(Color.black.opacity(0.30), in: shape)
        }
    }
}

extension View {
    func glassPanel(cornerRadius: CGFloat = 20) -> some View {
        modifier(GlassBackground(cornerRadius: cornerRadius))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.black.opacity(0.9))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                Color.white.opacity(configuration.isPressed ? 0.78 : 0.94),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

struct SubtleButtonStyle: ButtonStyle {
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .medium))
            .foregroundStyle(SceneStyle.primary)
            .padding(.horizontal, compact ? 10 : 14)
            .padding(.vertical, compact ? 5 : 8)
            .background(
                Color.white.opacity(configuration.isPressed ? 0.20 : 0.11),
                in: RoundedRectangle(cornerRadius: compact ? 7 : 9, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: compact ? 7 : 9, style: .continuous))
    }
}
