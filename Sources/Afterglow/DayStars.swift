import AfterglowCore
import SwiftUI

struct DayStars: View {
    let model: DayModel

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(hoverLabel)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(SceneStyle.secondary)
                .sceneTextShadow()
                .frame(height: 14, alignment: .trailing)
                .opacity(model.hoveredStarDate == nil ? 0 : 1)

            HStack(alignment: .top, spacing: 5) {
                ForEach(Array(model.starDays.enumerated()), id: \.element.id) { index, star in
                    starButton(star: star, index: index, count: model.starDays.count)
                }
            }
        }
    }

    private var hoverLabel: String {
        guard let date = model.hoveredStarDate,
              let star = model.starDays.first(where: { $0.date == date }) else { return " " }
        return "\(Formatting.dateLong(star.date)), \(Formatting.duration(star.total))"
    }

    private func starButton(star: DayStar, index: Int, count: Int) -> some View {
        let maxTotal = model.starDays.map(\.total).max() ?? 0
        let ratio = maxTotal > 0 ? sqrt(max(0, star.total) / maxTotal) : 0
        let diameter = 2 + 5 * ratio
        let selected = model.calendar.isDate(star.date, inSameDayAs: model.selectedDay)
        let middle = Double(count - 1) / 2
        let normalized = middle > 0 ? (Double(index) - middle) / middle : 0
        let arcOffset = -14 * (1 - normalized * normalized)
        let label = "\(Formatting.dateLong(star.date)), \(Formatting.duration(star.total))"

        return Button {
            model.selectDay(star.date)
        } label: {
            ZStack(alignment: .top) {
                Circle()
                    .fill(Color.white.opacity(selected ? 1 : 0.62))
                    .frame(width: diameter, height: diameter)
                    .shadow(color: .white.opacity(selected ? 0.95 : 0.35), radius: selected ? 7 : 3)
                    .shadow(color: .white.opacity(selected ? 0.7 : 0), radius: 2)
                    .frame(width: 10, height: 16)
                if selected {
                    Text(Formatting.shortDate(star.date))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(SceneStyle.primary)
                        .sceneTextShadow()
                        .fixedSize()
                        .offset(y: 18)
                }
            }
            .frame(width: 10, height: 34, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(y: arcOffset)
        .onHover { hovering in
            if hovering {
                model.hoveredStarDate = star.date
            } else if model.hoveredStarDate == star.date {
                model.hoveredStarDate = nil
            }
        }
        .accessibilityLabel(label)
        .accessibilityHint("Show this day")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
