import SwiftUI

struct CameraRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let name: String
    let isOnline: Bool
    let batteryLevel: Int?
    let latest: CareEvent?
    let lastSeen: Date?
    var referenceDate: Date = Date()

    private var status: String {
        isOnline ? String(localized: "online") : String(localized: "offline")
    }

    private let detailSeparator = String(localized: "camera_detail_separator", table: "Monitor")

    private func batteryText(_ level: Int) -> String {
        String(format: String(localized: "battery_format", table: "Monitor"), level)
    }

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        layout {
            Image(systemName: "video")
                .font(.title3)
                .foregroundStyle(isOnline ? Color.mioTextPrimary : Color.mioTextSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(isOnline ? Color.mioTextPrimary : Color.mioTextSecondary)
                if isOnline, let batteryLevel, batteryLevel > 20 {
                    Text("\(Text(status).foregroundColor(.mioSuccess))\(detailSeparator)\(batteryText(batteryLevel))")
                        .accessibilityLabel("\(status), \(batteryText(batteryLevel))")
                } else {
                    Text(status)
                        .foregroundStyle(isOnline ? Color.mioSuccess : Color.mioTextSecondary)
                        .accessibilityHidden(true)
                }
                if !isOnline, let lastSeen {
                    Text(String(
                        format: String(localized: "last_seen_format", table: "Monitor"),
                        monitorDayAndTime(lastSeen, referenceDate: referenceDate)
                    ))
                } else if isOnline {
                    if let batteryLevel, batteryLevel <= 20 {
                        let warning = String(localized: "battery_low", table: "Monitor")
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: BatteryDisplay.icon(level: batteryLevel))
                            Text("\(batteryText(batteryLevel))\(detailSeparator)\(warning)")
                        }
                        .accessibilityElement(children: .ignore)
                            .foregroundStyle(Color.mioError)
                            .accessibilityLabel("\(batteryText(batteryLevel)), \(warning)")
                    }
                    if let latest {
                        Text("\(latest.kind.monitorName) \(latest.occurredAt.formatted(date: .omitted, time: .shortened))")
                    }
                }
            }
            .font(.footnote)
            .foregroundStyle(Color.mioTextSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            if isOnline && !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(Color.mioTextPrimary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 10)
        .frame(minHeight: 50)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(status)
    }
}

private func monitorDayAndTime(_ date: Date, referenceDate: Date) -> String {
    let calendar = Calendar.current
    let time = date.formatted(date: .omitted, time: .shortened)
    if calendar.isDate(date, inSameDayAs: referenceDate) { return time }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: referenceDate),
       calendar.isDate(date, inSameDayAs: yesterday) {
        return "\(String(localized: "yesterday", table: "Monitor")) \(time)"
    }
    return date.formatted(date: .abbreviated, time: .shortened)
}
