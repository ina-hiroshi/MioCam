import SwiftUI

struct BatteryBadge: View {
    let level: Int?
    let showsPercent: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if let level, (0...100).contains(level) {
            let low = level <= 20
            let percent = level.formatted(.percent.scale(1))
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 4))
                : AnyLayout(HStackLayout(spacing: 4))

            layout {
                Image(systemName: symbol(for: level))
                    .foregroundStyle(.white)
                if showsPercent || low {
                    Text(percent)
                        .monospacedDigit()
                        .lineLimit(1)
                        .foregroundStyle(low ? Color(red: 1, green: 180.0 / 255, blue: 172.0 / 255) : .white)
                }
            }
            .font(.subheadline.weight(.semibold))
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("battery"))
            .accessibilityValue(Text(low
                ? String(format: String(localized: "battery_percent_low"), percent)
                : percent))
        }
    }

    private func symbol(for level: Int) -> String {
        switch level {
        case 0: return "battery.0percent"
        case 1...25: return "battery.25percent"
        case 26...50: return "battery.50percent"
        case 51...75: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}
