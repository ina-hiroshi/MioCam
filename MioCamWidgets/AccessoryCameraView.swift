import SwiftUI
import WidgetKit

struct AccessoryCameraView: View {
    let entry: CameraWidgetEntry
    let kind: CameraWidgetKind
    let family: WidgetFamily

    private var palette: WidgetPalette { WidgetPalette(dark: true, standBy: false, monochrome: true) }

    var body: some View {
        if let camera = entry.camera {
            if !camera.isOnline {
                status(camera, icon: "video.slash", text: WidgetCopy.string("offline"))
            } else if kind == .battery {
                battery(camera)
            } else if let event = camera.lastEvent {
                voice(camera, event: event)
            } else {
                status(camera, icon: "waveform", text: WidgetCopy.string("empty"))
            }
        } else {
            Label(WidgetCopy.string(entry.unavailableMessageKey), systemImage: "video.slash")
                .font(.caption2).minimumScaleFactor(0.55)
        }
    }

    private func status(_ camera: WidgetCamera, icon: String, text: String) -> some View {
        let seen = camera.isOnline ? nil : camera.lastSeenAt.map {
            WidgetCopy.string("seen", widgetTime($0, relativeTo: entry.date))
        }
        return Group {
            if family == .accessoryInline {
                Label([camera.displayName, text, seen].compactMap { $0 }.joined(separator: " · "), systemImage: icon)
                    .accessibilityLabel([camera.name, text, seen].compactMap { $0 }.joined(separator: " · "))
            } else {
                VStack(alignment: family == .accessoryRectangular ? .leading : .center, spacing: 2) {
                    Label(text, systemImage: icon)
                    if let seen { Text(seen) }
                    if entry.stale { Text(WidgetCopy.string("stale")) }
                }
                .font(.caption2).lineLimit(2).minimumScaleFactor(0.55)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func battery(_ camera: WidgetCamera) -> some View {
        let level = camera.batteryLevel
        let percent = level?.formatted(.percent.scale(1)) ?? "—"
        return ZStack {
            AccessoryWidgetBackground()
            Circle().strokeBorder(.primary.opacity(0.35), lineWidth: 4).padding(3)
            if let level {
                Circle().trim(from: 0, to: CGFloat(min(100, max(0, level))) / 100)
                    .stroke(.primary, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90)).padding(5).widgetAccentable()
            }
            VStack(spacing: 1) {
                Image(systemName: entry.stale ? "arrow.clockwise" : (level ?? 100) <= 20 ? "battery.25percent" : "video")
                    .font(.caption2)
                Text(level?.formatted() ?? "—").font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
            }
            .padding(9)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([camera.name, WidgetCopy.string((level ?? 100) <= 20 ? "low" : "battery", percent),
                             entry.stale ? WidgetCopy.string("stale") : nil].compactMap { $0 }.joined(separator: ", "))
    }

    private func voice(_ camera: WidgetCamera, event: WidgetEvent) -> some View {
        let elapsed = WidgetElapsed(event: event, at: entry.date).text
        let cry = event.kind == .cry
        let icon = cry ? "drop" : "pawprint"
        let lead = WidgetCopy.string(cry ? "since_cry" : "since_pet")
        let inline = WidgetCopy.string("inline", camera.name, lead, elapsed)
        let stale = entry.stale ? WidgetCopy.string("stale") : nil
        return Group {
            switch family {
            case .accessoryInline:
                let visible = WidgetCopy.string("inline", camera.displayName, lead, elapsed)
                Label([visible, stale].compactMap { $0 }.joined(separator: " · "), systemImage: icon)
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 1) {
                    Text(camera.displayName).font(.caption)
                    Text(WidgetCopy.string(cry ? "rect_cry" : "rect_pet", elapsed))
                        .font(.headline).minimumScaleFactor(0.65).widgetAccentable()
                    if let stale {
                        Text(stale).font(.caption2)
                    } else {
                        WidgetWave(camera: camera, end: entry.date, palette: palette).frame(height: 20).widgetAccentable()
                    }
                }
                .lineLimit(1)
            default:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 2) {
                        Image(systemName: entry.stale ? "arrow.clockwise" : icon).font(.caption)
                        Text(elapsed).font(.system(.headline, design: .rounded).monospacedDigit())
                            .lineLimit(2).minimumScaleFactor(0.55)
                    }
                    .padding(6).widgetAccentable()
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([inline, stale].compactMap { $0 }.joined(separator: ", "))
    }
}
