import AfterglowCore
import SwiftUI

struct TimeAxis: View {
    let model: DayModel
    let size: CGSize

    private static let steps: [Double] = [60, 120, 180, 240, 360, 720]
    private static let minimumSpacing: CGFloat = 58

    var body: some View {
        let span = max(1, model.scene.viewEnd - model.scene.viewStart)
        let pixelsPerHour = size.width * 60 / span
        let stepMinutes = Self.steps.first { ($0 / 60) * pixelsPerHour >= Self.minimumSpacing } ?? 720
        let stepHours = Int(stepMinutes / 60)
        let firstHour = Int((model.scene.viewStart / 60).rounded(.up))
        let lastHour = Int((model.scene.viewEnd / 60).rounded(.down))
        let y = size.height * SceneState.horizon + 8

        ZStack(alignment: .topLeading) {
            ForEach(Array(firstHour...max(firstHour, lastHour)), id: \.self) { hour in
                if hour % stepHours == 0, hour >= 0, hour <= 24 {
                    let minute = Double(hour) * 60
                    let x = size.width * (minute - model.scene.viewStart) / span
                    if x >= 16, x <= size.width - 16 {
                        Text(hourLabel(hour))
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(SceneStyle.secondary)
                            .sceneTextShadow()
                            .position(x: x, y: y + 7)
                    }
                }
            }
        }
    }

    private func hourLabel(_ hour: Int) -> String {
        let clamped = max(0, min(23, hour % 24))
        let date = model.calendar.date(byAdding: .hour, value: clamped, to: model.selectedDay) ?? model.selectedDay
        return date.formatted(.dateTime.hour())
    }
}
