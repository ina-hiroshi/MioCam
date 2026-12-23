import Foundation

struct WidgetCamera: Codable, Identifiable {
    let id: String
    let name: String
    let isOnline: Bool
    let lastSeenAt: Date?
    let batteryLevel: Int?
    let lastEvent: WidgetEvent?
    let events: [WidgetEvent]

    var displayName: String {
        let suffix = "のカメラ"
        guard name.hasSuffix(suffix), name.count > suffix.count else { return name }
        return String(name.dropLast(suffix.count))
    }

    var url: URL? {
        var components = URLComponents()
        components.scheme = "miocam"
        components.host = "camera"
        components.percentEncodedPath = "/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        return components.url
    }
}

struct WidgetSnapshot: Codable {
    let generatedAt: Date
    let cameras: [WidgetCamera]

    /// 表示するカメラ。ウィジェットの設定で選んだものを優先し、なければ最後に見たカメラにする
    func cameraID(chosen: String?, lastViewed: String?) -> String? {
        if let chosen { return chosen }
        return cameras.contains { $0.id == lastViewed } ? lastViewed : nil
    }

    static func sample(at date: Date) -> WidgetSnapshot {
        let bedroom = [
            WidgetEvent(kind: .cry, at: date.addingTimeInterval(-133 * 60)),
            WidgetEvent(kind: .cry, at: date.addingTimeInterval(-29 * 60))
        ]
        let living = [WidgetEvent(kind: .bark, at: date.addingTimeInterval(-55 * 60))]
        return WidgetSnapshot(generatedAt: date, cameras: [
            WidgetCamera(id: "sample-bedroom", name: WidgetCopy.string("bedroom"), isOnline: true,
                         lastSeenAt: date, batteryLevel: 82, lastEvent: bedroom.last, events: bedroom),
            WidgetCamera(id: "sample-living", name: WidgetCopy.string("living"), isOnline: true,
                         lastSeenAt: date, batteryLevel: 15, lastEvent: living.last, events: living)
        ])
    }
}

enum WidgetCopy {
    static func string(_ key: String, _ arguments: CVarArg...) -> String {
        let format = previewStrings[key] ??
            Bundle.main.localizedString(forKey: key, value: english[key] ?? key, table: nil)
        return String(format: format, locale: Locale.current, arguments: arguments)
    }

    private static let previewStrings: [String: String] = {
        // アプリ内の見本にもウィジェットと同じ翻訳を使う。
        guard let directory = Bundle.main.resourceURL?.appendingPathComponent("WidgetStrings"),
              let children = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return [:] }
        let languages = children.filter { $0.pathExtension == "lproj" }
            .map { $0.deletingPathExtension().lastPathComponent }
        guard let language = Bundle.preferredLocalizations(from: languages).first else { return [:] }
        let url = directory.appendingPathComponent(language + ".lproj").appendingPathComponent("Localizable.strings")
        return NSDictionary(contentsOf: url) as? [String: String] ?? [:]
    }()

    private static let english: [String: String] = [
        "bedroom": "Bedroom", "living": "Living room", "cry": "Crying", "pet": "Animal sound",
        "since_cry": "Since the last cry", "since_pet": "Since the last animal sound",
        "minutes": "%d min", "hours": "%d hr", "days": "%d d", "minute_unit": "min",
        "hour_unit": "hr", "day_unit": "d", "now": "Just now", "empty": "No records yet",
        "offline": "Disconnected", "seen": "Last seen %@", "updated": "Updated %@",
        "yesterday": "Yesterday %@", "last_night": "Last night %@", "battery": "Battery %@",
        "low": "Low battery %@", "open": "Tap to check", "stale": "Couldn’t refresh",
        "connect": "Open the app and connect a camera.",
        "inline": "%@ · %@ %@"
    ]
}

struct WidgetElapsed {
    let number: Int
    let unit: String
    let text: String

    init(event: WidgetEvent, at date: Date) {
        let minutes = Int(max(0, date.timeIntervalSince(event.at)) / 60)
        switch minutes {
        case 0:
            number = 0
            unit = ""
            text = WidgetCopy.string("now")
        case 1..<60:
            number = minutes
            unit = WidgetCopy.string("minute_unit")
            text = WidgetCopy.string("minutes", number)
        case 60..<1440:
            number = minutes / 60
            unit = WidgetCopy.string("hour_unit")
            text = WidgetCopy.string("hours", number)
        default:
            number = minutes / 1440
            unit = WidgetCopy.string("day_unit")
            text = WidgetCopy.string("days", number)
        }
    }
}

func widgetTime(_ date: Date, relativeTo end: Date? = nil) -> String {
    let clock = date.formatted(date: .omitted, time: .shortened)
    guard let end, !Calendar.current.isDate(date, inSameDayAs: end) else { return clock }
    let calendar = Calendar.current
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: end),
       calendar.isDate(date, inSameDayAs: yesterday) {
        return WidgetCopy.string(calendar.component(.hour, from: date) >= 18 ? "last_night" : "yesterday", clock)
    }
    return date.formatted(date: .abbreviated, time: .shortened)
}
