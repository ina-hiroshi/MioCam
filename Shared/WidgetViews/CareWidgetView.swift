import SwiftUI

struct WidgetPalette {
    let dark: Bool
    let standBy: Bool
    let monochrome: Bool

    private func color(_ light: UInt32, _ darkValue: UInt32) -> Color {
        let rgb = dark || standBy ? darkValue : light
        return Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }

    var background: Color { color(0xFFF8F0, 0x1C1C1E) }
    var text: Color { monochrome || standBy ? Color.primary : color(0x2D2D2D, 0xF5F5F5) }
    var muted: Color { monochrome ? Color.primary : color(0x6B6460, standBy ? 0xC9C4C0 : 0xB9B2AD) }
    var cry: Color { monochrome ? Color.primary : color(0xB34E14, 0xFFB088) }
    var pet: Color { monochrome ? Color.primary : color(0x1F7474, 0x8ED8D8) }
    var alert: Color { monochrome ? Color.primary : color(0xC22F2F, 0xFF8A80) }
    var quiet: Color { monochrome ? Color.primary.opacity(0.5) : color(0xDCCFC4, standBy ? 0x5A5558 : 0x4A4649) }
}

private struct WavePath: Shape {
    let peaks: [CareTimeline.Peak]
    let half: CGFloat
    let right: CGFloat
    let voice: WidgetVoice?

    func path(in rect: CGRect) -> Path {
        let baseline = rect.height * 0.8
        var path = Path()
        var start: CGFloat = 1.2
        for peak in peaks {
            let left = CGFloat(peak.center) - half
            let right = CGFloat(peak.center) + half
            if voice == nil {
                path.move(to: CGPoint(x: start, y: baseline))
                path.addLine(to: CGPoint(x: left, y: baseline))
            } else if (voice == .cry) == (peak.kind == .cry) {
                func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    CGPoint(x: CGFloat(peak.center) + x * half / 9, y: y * rect.height / 30)
                }
                path.move(to: point(-9, 24))
                if peak.kind == .cry {
                    path.addCurve(to: point(0, 3), control1: point(-4, 24), control2: point(-4, 3))
                    path.addCurve(to: point(9, 24), control1: point(4, 3), control2: point(4, 24))
                } else {
                    path.addCurve(to: point(-4, 10), control1: point(-6, 24), control2: point(-7, 10))
                    path.addCurve(to: point(0, 24), control1: point(-1, 10), control2: point(-2, 24))
                    path.addCurve(to: point(4, 10), control1: point(2, 24), control2: point(1, 10))
                    path.addCurve(to: point(9, 24), control1: point(7, 10), control2: point(6, 24))
                }
            }
            start = right
        }
        if voice == nil {
            path.move(to: CGPoint(x: start, y: baseline))
            path.addLine(to: CGPoint(x: right, y: baseline))
        }
        return path
    }
}

struct WidgetWave: View {
    let camera: WidgetCamera
    let end: Date
    let palette: WidgetPalette

    var body: some View {
        GeometryReader { geometry in
            let right = max(0, geometry.size.width - 5)
            let width = max(0, right - 1.2)
            let half = min(geometry.size.height * 0.3, width * 0.045)
            let peaks = CareTimeline.peaks(events: camera.events, endingAt: end,
                                           width: Double(width), halfWidth: Double(half), trailingClearance: 5)
                .map { CareTimeline.Peak(center: $0.center + 1.2, kind: $0.kind) }
            let stroke = StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
            ZStack {
                WavePath(peaks: peaks, half: half, right: right, voice: nil).stroke(palette.quiet, style: stroke)
                WavePath(peaks: peaks, half: half, right: right, voice: .cry).stroke(palette.cry, style: stroke)
                WavePath(peaks: peaks, half: half, right: right, voice: .bark).stroke(palette.pet, style: stroke)
                Circle().fill(palette.text).frame(width: 6.8, height: 6.8)
                    .position(x: right, y: geometry.size.height * 0.8)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct WidgetBatteryIcon: View {
    let level: Int
    let large: Bool

    var body: some View {
        GeometryReader { geometry in
            let scale = geometry.size.width / 23
            RoundedRectangle(cornerRadius: 3 * scale)
                .strokeBorder(lineWidth: 1.4 * scale)
                .frame(width: 19 * scale, height: 11 * scale)
                .position(x: 10 * scale, y: geometry.size.height / 2)
            Capsule().frame(width: 1.4 * scale, height: 4.6 * scale)
                .position(x: 21.4 * scale, y: geometry.size.height / 2)
            let fill = max(2, 14 * CGFloat(min(100, max(0, level))) / 100) * scale
            RoundedRectangle(cornerRadius: 1.4 * scale).frame(width: fill, height: 6 * scale)
                .position(x: 3 * scale + fill / 2, y: geometry.size.height / 2)
        }
        .frame(width: large ? 34 : 23, height: large ? 18 : 12)
        .accessibilityHidden(true)
    }
}

struct CareWidgetView: View {
    enum Size { case small, medium, large }

    let snapshot: WidgetSnapshot
    let date: Date
    let size: Size
    var selectedID: String? = nil
    var stale = false
    var standBy = false
    var monochrome = false
    var accent: (AnyView) -> AnyView = { $0 }

    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize = 38.0
    @ScaledMetric(relativeTo: .body) private var unitSize = 17.0
    @ScaledMetric(relativeTo: .caption) private var detailSize = 12.0

    private var palette: WidgetPalette {
        WidgetPalette(dark: colorScheme == .dark, standBy: standBy, monochrome: monochrome)
    }

    private var cameras: [WidgetCamera] {
        let main: WidgetCamera?
        if let selectedID {
            main = snapshot.cameras.first(where: { $0.id == selectedID })
        } else {
            main = snapshot.cameras.first
        }
        guard let main else { return [] }
        return [main] + Array(snapshot.cameras.filter { $0.id != main.id }.prefix(1))
    }

    var body: some View {
        Group {
            if let camera = cameras.first {
                switch size {
                case .small: small(camera)
                case .medium: medium(camera)
                case .large: large(camera)
                }
            } else {
                Text(WidgetCopy.string(selectedID == nil ? "connect" : "reselect_camera")).font(.callout).minimumScaleFactor(0.65)
            }
        }
        .foregroundStyle(palette.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(standBy ? 0 : 16)
    }

    private var waveEnd: Date { stale ? snapshot.generatedAt : date }

    private func header(_ camera: WidgetCamera, battery: Bool = true) -> some View {
        HStack(spacing: 6) {
            Text(camera.displayName).accessibilityLabel(camera.name)
                .font(.system(size: detailSize * (standBy ? 22.0 / 12 : 13.0 / 12), weight: .semibold))
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            if !camera.isOnline {
                Image(systemName: "video.slash").font(.caption)
            } else if battery, let level = camera.batteryLevel {
                let low = level <= 20
                HStack(spacing: 3) {
                    WidgetBatteryIcon(level: level, large: standBy)
                    Text(level, format: .percent.scale(1)).monospacedDigit()
                }
                .font(.system(size: detailSize, weight: .semibold))
                .foregroundStyle(low ? palette.alert : palette.muted)
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel(WidgetCopy.string(low ? "low" : "battery", level.formatted(.percent.scale(1))))
            }
        }
    }

    private func hero(_ camera: WidgetCamera) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !camera.isOnline {
                if let seen = camera.lastSeenAt {
                    detail(WidgetCopy.string("seen", widgetTime(seen, relativeTo: date)))
                }
                accent(AnyView(Text(WidgetCopy.string("offline"))
                    .font(.system(size: unitSize * 22 / 17, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.alert).lineLimit(2).minimumScaleFactor(0.6)))
            } else if let event = camera.lastEvent {
                detail(WidgetCopy.string(event.kind == .cry ? "since_cry" : "since_pet"), size: standBy ? 20 : 12)
                let elapsed = WidgetElapsed(event: event, at: date)
                let value = elapsed.unit.isEmpty
                    ? Text(elapsed.text).font(.system(size: unitSize * (standBy ? 2 : 1), weight: .bold, design: .rounded))
                    : Text(elapsed.number.formatted()).font(.system(size: heroSize * (standBy ? 84.0 / 38 : 1), weight: .bold, design: .rounded))
                      + Text("\u{200A}" + elapsed.unit).font(.system(size: unitSize * (standBy ? 2 : 1), weight: .bold, design: .rounded))
                accent(AnyView(value.monospacedDigit().lineLimit(1).minimumScaleFactor(0.45)
                    .accessibilityLabel(elapsed.text)))
            } else {
                accent(AnyView(Text(WidgetCopy.string("empty")).font(.headline)
                    .lineLimit(2).minimumScaleFactor(0.65)))
            }
        }
    }

    private func detail(_ value: String, size: Double = 11) -> some View {
        Text(value).font(.system(size: detailSize * size / 12)).monospacedDigit()
            .foregroundStyle(palette.muted).lineLimit(1).minimumScaleFactor(0.6)
    }

    private var update: some View {
        detail(WidgetCopy.string("updated", widgetTime(snapshot.generatedAt, relativeTo: date)))
    }

    private var scale: some View {
        HStack {
            detail(widgetTime(waveEnd.addingTimeInterval(-CareTimeline.duration), relativeTo: waveEnd), size: standBy ? 15 : 11)
            Spacer(minLength: 2)
            detail(widgetTime(waveEnd), size: standBy ? 15 : 11)
        }
        .accessibilityHidden(true)
    }

    private func wave(_ camera: WidgetCamera, height: CGFloat) -> some View {
        accent(AnyView(WidgetWave(camera: camera, end: waveEnd, palette: palette)))
            .frame(height: height)
    }

    private func small(_ camera: WidgetCamera) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(camera)
            Spacer(minLength: 3)
            hero(camera)
            if camera.isOnline {
                wave(camera, height: standBy ? 52 : stale ? 20 : 30).padding(.top, stale ? 3 : 8)
                scale.padding(.top, 3)
            } else if !stale {
                detail(WidgetCopy.string("open")).padding(.top, 3)
            }
            if stale {
                HStack(spacing: 4) {
                    detail(WidgetCopy.string("stale"))
                    update
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func medium(_ camera: WidgetCamera) -> some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                header(camera, battery: false)
                Spacer(minLength: 3)
                hero(camera)
                update.padding(.top, 3)
                if stale { detail(WidgetCopy.string("stale")) }
            }
            .frame(maxWidth: 112, maxHeight: .infinity, alignment: .leading)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                lanes(height: 24)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func lanes(height: CGFloat) -> some View {
        VStack(spacing: 9) {
            ForEach(cameras) { camera in
                VStack(spacing: 3) {
                    header(camera)
                    if !camera.isOnline, let seen = camera.lastSeenAt {
                        detail(WidgetCopy.string("seen", widgetTime(seen, relativeTo: date)))
                    }
                    wave(camera, height: height)
                }
            }
        }
        scale.padding(.top, 3)
    }

    private struct Record {
        let camera: WidgetCamera
        let event: WidgetEvent
    }

    private var records: [Record] {
        Array(cameras.flatMap { camera in camera.events.map { Record(camera: camera, event: $0) } }
            .sorted { $0.event.at > $1.event.at }.prefix(3))
    }

    private func large(_ camera: WidgetCamera) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(camera.displayName).accessibilityLabel(camera.name)
                        .font(.system(size: detailSize * 13 / 12, weight: .semibold)).lineLimit(1)
                    Spacer()
                    update
                }
                hero(camera).padding(.top, 6)
                if stale { detail(WidgetCopy.string("stale")) }
                Spacer(minLength: 8)
                lanes(height: 24)
            }
            .accessibilityElement(children: .combine)
            if let url = URL(string: "miocam://records"), !records.isEmpty {
                ViewThatFits(in: .vertical) {
                    recordRows(records, url: url)
                    recordRows(Array(records.prefix(2)), url: url)
                    recordRows(Array(records.prefix(1)), url: url)
                }
                .padding(.top, 8)
            }
        }
    }

    private func recordRows(_ records: [Record], url: URL) -> some View {
        VStack(spacing: 0) {
            ForEach(records.indices, id: \.self) { index in
                let record = records[index]
                let cry = record.event.kind == .cry
                Rectangle().fill(palette.quiet).frame(height: 1).accessibilityHidden(true)
                Link(destination: url) {
                    HStack(spacing: 8) {
                        Image(systemName: cry ? "drop" : "pawprint").font(.system(size: 19))
                            .foregroundStyle(cry ? palette.cry : palette.pet).frame(width: 22)
                            .accessibilityHidden(true)
                        Text(WidgetCopy.string(cry ? "cry" : "pet"))
                        Text(record.camera.displayName).accessibilityLabel(record.camera.name)
                            .font(.system(size: detailSize * 13 / 12))
                            .foregroundStyle(palette.muted)
                        Spacer(minLength: 0)
                        Text(widgetTime(record.event.at)).fontWeight(.semibold).monospacedDigit()
                    }
                    .font(.system(size: detailSize * 15 / 12))
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .padding(.vertical, 8)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
