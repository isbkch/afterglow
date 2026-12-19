import AfterglowCore
import Foundation
import SwiftUI

enum Formatting {
    /// "6h 12m", "1h 24m", "48m", "0m".
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds / 60).rounded())
        let hours = minutes / 60
        let rest = minutes % 60
        if hours > 0 {
            return "\(hours)h \(String(format: "%02d", rest))m"
        }
        return "\(rest)m"
    }

    /// "9:10 AM" or "09:10", as the person set their Mac.
    static func time(_ date: Date, calendar: Calendar = .current) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    /// "Friday, December 18".
    static func dateLong(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }

    /// "Thursday".
    static func weekday(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide))
    }

    /// "Dec 18".
    static func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// "Fri, Dec 18".
    static func copyDate(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    static func copyText(
        date: Date,
        interval: DateInterval,
        total: TimeInterval,
        usage: [AppUsage],
        calendar: Calendar = .current,
        name: (String) -> String
    ) -> String {
        let range = "\(time(interval.start, calendar: calendar)) to \(time(interval.end, calendar: calendar))"
        var lines = ["\(copyDate(date)), \(range), \(duration(total))"]
        for app in usage {
            lines.append("\(name(app.bundleID)) \(duration(app.seconds))")
        }
        return lines.joined(separator: "\n")
    }
}

enum SceneStyle {
    static let primary = Color.white.opacity(0.95)
    static let secondary = Color.white.opacity(0.62)

    /// Palette lights are linear Display P3; gamma-encode them for display.
    static func slotColor(_ slot: Int) -> Color {
        let index = max(0, min(Palette.light.count - 1, slot))
        let light = Palette.light[index]
        return Color(
            .displayP3,
            red: linearToSRGB(Double(light.x)),
            green: linearToSRGB(Double(light.y)),
            blue: linearToSRGB(Double(light.z)),
            opacity: 1
        )
    }

    private static func linearToSRGB(_ value: Double) -> Double {
        let c = max(0, min(1, value))
        let encoded = c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
        return max(0, min(1, encoded))
    }
}

extension View {
    func sceneTextShadow() -> some View {
        shadow(color: .black.opacity(0.68), radius: 8, x: 0, y: 1)
    }
}
