import AfterglowCore
import SwiftUI

struct MenuBarLabel: View {
    let model: DayModel

    var body: some View {
        Group {
            if let run = model.menuBarRunText {
                Label(run, systemImage: "sun.horizon")
            } else {
                Image(systemName: "sun.horizon")
            }
        }
        .onAppear { model.start() }
        .accessibilityLabel(model.menuBarRunText.map { "Afterglow, \($0) without a break" } ?? "Afterglow")
    }
}

struct MenuBarView: View {
    let model: DayModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.hasRealData {
                runSection
                Text("Today \(Formatting.duration(model.todayTotal))")
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(SceneStyle.secondary)
                if let bundleID = model.frontmostBundleID {
                    HStack(spacing: 8) {
                        Image(nsImage: AppIdentity.shared.icon(for: bundleID))
                            .resizable()
                            .frame(width: 16, height: 16)
                        Text(AppIdentity.shared.name(for: bundleID))
                            .font(.system(size: 13))
                            .foregroundStyle(SceneStyle.primary)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("In front: \(AppIdentity.shared.name(for: bundleID))")
                }
            } else {
                Text("Sample day")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SceneStyle.secondary)
                Text("Connect Screen Time to see your own run.")
                    .font(.system(size: 13))
                    .foregroundStyle(SceneStyle.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Button("Open Afterglow") { openMainWindow() }
                .accessibilityLabel("Open Afterglow")
            Button("Quit") { NSApp.terminate(nil) }
                .accessibilityLabel("Quit Afterglow")
        }
        .padding(16)
        .frame(width: 260, alignment: .leading)
    }

    @ViewBuilder
    private var runSection: some View {
        if let start = model.currentRunStart {
            VStack(alignment: .leading, spacing: 2) {
                Text(Formatting.duration(model.now.timeIntervalSince(start)))
                    .font(.system(size: 32, weight: .medium))
                    .fontWidth(.expanded)
                    .monospacedDigit()
                    .foregroundStyle(SceneStyle.primary)
                Text("without a break")
                    .font(.system(size: 12))
                    .foregroundStyle(SceneStyle.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(Formatting.duration(model.now.timeIntervalSince(start))) without a break")
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text("On a break")
                    .font(.system(size: 22, weight: .medium))
                    .fontWidth(.expanded)
                    .foregroundStyle(SceneStyle.primary)
                Text("No run of screen time right now")
                    .font(.system(size: 12))
                    .foregroundStyle(SceneStyle.secondary)
            }
        }
    }

    private func openMainWindow() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
