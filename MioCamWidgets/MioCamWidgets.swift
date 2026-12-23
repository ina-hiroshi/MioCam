import SwiftUI
import WidgetKit

enum CameraWidgetKind: String {
    case care = "MioCamCare"
    case battery = "MioCamBattery"
    case elapsed = "MioCamElapsed"

    func isHome(_ family: WidgetFamily) -> Bool {
        self == .care && family != .accessoryInline && family != .accessoryRectangular
    }

    var families: [WidgetFamily] {
        switch self {
        case .care: return [.systemSmall, .systemMedium, .systemLarge, .accessoryInline, .accessoryRectangular]
        case .battery, .elapsed: return [.accessoryCircular]
        }
    }

    var title: String {
        switch self {
        case .care: return "title_care"
        case .battery: return "title_battery"
        case .elapsed: return "title_elapsed"
        }
    }

    var summary: String {
        switch self {
        case .care: return "desc_care"
        case .battery: return "desc_battery"
        case .elapsed: return "desc_elapsed"
        }
    }
}

@main
struct MioCamWidgets: WidgetBundle {
    var body: some Widget {
        CameraWidget(kind: .care)
        CameraWidget(kind: .battery)
        CameraWidget(kind: .elapsed)
    }
}

struct CameraWidget: Widget {
    private let kind: CameraWidgetKind

    /// Widget プロトコルが求める引数なしの初期化
    init() { kind = .care }

    init(kind: CameraWidgetKind) { self.kind = kind }

    var body: some WidgetConfiguration {
        if #available(iOS 17.0, *) {
            return AppIntentConfiguration(kind: kind.rawValue, intent: ChooseWidgetCamera.self,
                                   provider: IntentCameraProvider()) { entry in
                CameraWidgetContent(entry: entry, kind: kind)
            }
            .configurationDisplayName(Text(LocalizedStringKey(kind.title)))
            .description(Text(LocalizedStringKey(kind.summary)))
            .supportedFamilies(kind.families)
            .contentMarginsDisabled()
        } else {
            return StaticConfiguration(kind: kind.rawValue, provider: StaticCameraProvider()) { entry in
                CameraWidgetContent(entry: entry, kind: kind)
            }
            .configurationDisplayName(Text(LocalizedStringKey(kind.title)))
            .description(Text(LocalizedStringKey(kind.summary)))
            .supportedFamilies(kind.families)
        }
    }
}

private struct CameraWidgetContent: View {
    let entry: CameraWidgetEntry
    let kind: CameraWidgetKind

    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let home = kind.isHome(family)
        let palette = WidgetPalette(dark: colorScheme == .dark, standBy: false, monochrome: false)
        let background = home ? palette.background : Color.clear
        Group {
            if #available(iOS 17.0, *) {
                ModernWidgetContent(entry: entry, kind: kind, home: home)
                    .containerBackground(for: .widget) { background }
            } else {
                ResolvedWidgetContent(entry: entry, kind: kind, standBy: false).background(background)
            }
        }
        .widgetURL(entry.camera?.url)
    }
}

private struct ResolvedWidgetContent: View {
    let entry: CameraWidgetEntry
    let kind: CameraWidgetKind
    let standBy: Bool

    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var rendering

    @ViewBuilder
    var body: some View {
        if kind.isHome(family) {
            if let snapshot = entry.snapshot {
                CareWidgetView(snapshot: snapshot, date: entry.date,
                               size: family == .systemLarge ? .large : family == .systemMedium ? .medium : .small,
                               selectedID: entry.cameraID, stale: entry.stale, standBy: standBy,
                               monochrome: rendering != .fullColor, accent: { AnyView($0.widgetAccentable()) })
            } else {
                Text(WidgetCopy.string(entry.stale ? "stale" : "connect")).font(.callout)
                    .minimumScaleFactor(0.65).padding(16)
            }
        } else {
            AccessoryCameraView(entry: entry, kind: kind, family: family)
        }
    }
}

@available(iOS 17.0, *)
private struct ModernWidgetContent: View {
    let entry: CameraWidgetEntry
    let kind: CameraWidgetKind
    let home: Bool

    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.widgetRenderingMode) private var rendering

    var body: some View {
        ResolvedWidgetContent(entry: entry, kind: kind,
                            standBy: home && !showsBackground && rendering == .fullColor)
    }
}
