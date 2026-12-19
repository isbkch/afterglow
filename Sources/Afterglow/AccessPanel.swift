import AppKit
import AfterglowCore
import SwiftUI

struct AccessPanel: View {
    let model: DayModel
    let size: CGSize

    private var variant: AccessVariant {
        switch model.access {
        case .noUsage: return .noUsage
        case .unsupported: return .unsupported
        default: return .needed
        }
    }

    var body: some View {
        ZStack {
            panel
                .frame(width: min(460, max(280, size.width - 48)))
                .glassPanel(cornerRadius: 22)
                .shadow(color: .black.opacity(0.45), radius: 28, x: 0, y: 12)
        }
        .frame(width: size.width, height: size.height)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("See your own day")
                .font(.system(size: 26, weight: .medium))
                .fontWidth(.expanded)
                .foregroundStyle(SceneStyle.primary)
            Text(bodyText)
                .font(.system(size: 14))
                .foregroundStyle(SceneStyle.primary.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Button(primaryTitle) { primaryAction() }
                        .buttonStyle(PrimaryButtonStyle())
                        .accessibilityLabel(primaryTitle)
                    Button("Show Afterglow in Finder") { showInFinder() }
                        .buttonStyle(SubtleButtonStyle())
                        .accessibilityLabel("Show Afterglow in Finder")
                }
                if variant == .needed {
                    Text("If Afterglow is not in the list, drag it in from the Finder.")
                        .font(.system(size: 12))
                        .foregroundStyle(SceneStyle.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 2)
            Button("Keep exploring the sample") { model.dismissAccessPanel() }
                .buttonStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(SceneStyle.secondary)
                .accessibilityLabel("Keep exploring the sample")
        }
        .padding(26)
    }

    private var bodyText: String {
        switch variant {
        case .needed:
            return "Afterglow reads the Screen Time history kept on this Mac. macOS asks you to allow that with Full Disk Access. Nothing leaves your Mac."
        case .noUsage:
            return "Screen Time is readable, but it has no app usage yet. Use your Mac for a while, then check again."
        case .unsupported:
            return "Screen Time on this Mac is stored in a layout Afterglow does not read yet. Your day will appear here once it is supported."
        }
    }

    private var primaryTitle: String {
        variant == .needed ? "Open Full Disk Access" : "Check again"
    }

    private func primaryAction() {
        switch variant {
        case .needed:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                NSWorkspace.shared.open(url)
            }
        case .noUsage, .unsupported:
            model.reloadNow()
        }
    }

    private func showInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }
}

enum AccessVariant {
    case needed
    case noUsage
    case unsupported
}
