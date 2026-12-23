import Foundation

enum WidgetVoice: String, Codable {
    case cry, bark, meow
}

struct WidgetEvent: Codable {
    let kind: WidgetVoice
    let at: Date
}

enum CareTimeline {
    static let duration: TimeInterval = 12 * 60 * 60

    struct Peak: Equatable {
        var center: Double
        var kind: WidgetVoice
    }

    static func peaks(
        events: [WidgetEvent], endingAt end: Date, width: Double, halfWidth: Double,
        trailingClearance: Double = 0
    ) -> [Peak] {
        let lastCenter = width - trailingClearance - halfWidth
        guard halfWidth > 0, lastCenter >= halfWidth else { return [] }
        let start = end.addingTimeInterval(-duration)
        var peaks: [Peak] = []
        var previousCenter: Double?
        for event in events.sorted(by: { $0.at < $1.at }) where (start...end).contains(event.at) {
            let position = event.at.timeIntervalSince(start) / duration * width
            let center = min(lastCenter, max(halfWidth, position))
            if let previousCenter, center - previousCenter <= 2 * halfWidth {
                if event.kind == .cry { peaks[peaks.count - 1].kind = .cry }
            } else {
                peaks.append(Peak(center: center, kind: event.kind))
            }
            previousCenter = center
        }
        return peaks
    }
}
