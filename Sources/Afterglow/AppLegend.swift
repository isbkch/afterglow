import AfterglowCore
import SwiftUI

struct AppLegend: View {
    let model: DayModel

    private var topApps: [AppUsage] { Array(model.timeline.apps.prefix(7)) }
    private var otherApps: [AppUsage] { Array(model.timeline.apps.dropFirst(7)) }

    var body: some View {
        if !model.timeline.apps.isEmpty {
            FlowLayout(spacing: 18, rowSpacing: 10) {
                ForEach(topApps) { app in
                    appButton(app: app, slot: model.slots.slot(for: app.bundleID))
                }
                if !otherApps.isEmpty {
                    otherButton
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func appButton(app: AppUsage, slot: Int) -> some View {
        let isolated = model.scene.isolatedSlot
        let isOn = isolated == slot
        let dimmed = isolated != nil && !isOn
        let name = AppIdentity.shared.name(for: app.bundleID)
        let time = Formatting.duration(app.seconds)

        return Button {
            model.scene.isolatedSlot = isOn ? nil : slot
        } label: {
            HStack(spacing: 7) {
                Image(nsImage: AppIdentity.shared.icon(for: app.bundleID))
                    .resizable()
                    .frame(width: 18, height: 18)
                Text(name)
                    .font(.system(size: 12, weight: isOn ? .semibold : .regular))
                    .foregroundStyle(isOn ? SceneStyle.primary : SceneStyle.primary.opacity(dimmed ? 0.55 : 0.88))
                    .lineLimit(1)
                Text(time)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(SceneStyle.secondary.opacity(dimmed ? 0.5 : 1))
                Circle()
                    .fill(SceneStyle.slotColor(slot))
                    .frame(width: 7, height: 7)
                    .opacity(isOn ? 1 : (dimmed ? 0.4 : 0.85))
            }
            .frame(height: 26)
            .padding(.horizontal, 6)
            .background(
                Color.white.opacity(isOn ? 0.12 : 0),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .sceneTextShadow()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name), \(time)")
        .accessibilityValue(isOn ? "Showing only this app" : "")
        .accessibilityHint(isOn ? "Show all apps" : "Show only this app")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var otherButton: some View {
        let total = otherApps.reduce(0) { $0 + $1.seconds }
        let count = otherApps.count
        let slot = Slots.other
        let isOn = model.scene.isolatedSlot == slot
        let dimmed = model.scene.isolatedSlot != nil && !isOn
        let time = Formatting.duration(total)

        return Button {
            model.scene.isolatedSlot = isOn ? nil : slot
        } label: {
            HStack(spacing: 7) {
                Text("\(count) more")
                    .font(.system(size: 12, weight: isOn ? .semibold : .regular))
                    .foregroundStyle(SceneStyle.primary.opacity(dimmed ? 0.55 : 0.88))
                Text(time)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(SceneStyle.secondary.opacity(dimmed ? 0.5 : 1))
                Circle()
                    .fill(SceneStyle.slotColor(slot))
                    .frame(width: 7, height: 7)
                    .opacity(isOn ? 1 : (dimmed ? 0.4 : 0.85))
            }
            .frame(height: 26)
            .padding(.horizontal, 6)
            .background(
                Color.white.opacity(isOn ? 0.12 : 0),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .sceneTextShadow()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(count) more apps, \(time)")
        .accessibilityValue(isOn ? "Showing only these apps" : "")
        .accessibilityHint(isOn ? "Show all apps" : "Show only these apps")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 18
    var rowSpacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += rowHeight + rowSpacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(widest, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += rowHeight + rowSpacing
                x = 0
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: bounds.minX + x, y: bounds.minY + y),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
