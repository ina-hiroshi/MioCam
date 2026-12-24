import SwiftUI

struct SoundNoticeState {
    let kind: CareSoundKind
    let elapsed: TimeInterval

    var isNew: Bool { elapsed < SoundEventPolicy.silenceInterval }
    var name: String { kind.monitorName }
    var icon: String { kind.isPet ? "pawprint" : "drop" }

    static func resolve(event: CareEvent?, now: Date) -> Self? {
        guard let event else { return nil }
        // 端末の時計がずれていても、経過を負にしない。
        let elapsed = max(0, now.timeIntervalSince(event.occurredAt))
        guard elapsed <= CareTimeline.duration else { return nil }
        return Self(kind: event.kind, elapsed: elapsed)
    }

    func relativeTime(locale: Locale) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.dateTimeStyle = .named
        let minutes = Int(elapsed / 60)
        let components: DateComponents
        switch minutes {
        case 0: components = DateComponents(second: 0)
        case 1..<60: components = DateComponents(minute: -minutes)
        default: components = DateComponents(hour: -(minutes / 60))
        }
        return formatter.localizedString(from: components)
    }
}

struct LiveSoundTimeline<Content: View>: View {
    let event: CareEvent?
    @ViewBuilder let content: (SoundNoticeState?) -> Content

    var body: some View {
        let now = Date()
        // 未来の記録も受け取った時点で表示する。
        let start = event.map { min($0.occurredAt, now) } ?? .distantFuture
        TimelineView(.periodic(from: start, by: 60)) { _ in
            content(SoundNoticeState.resolve(event: event, now: Date()))
        }
    }
}

struct LiveSoundBadge: View {
    let state: SoundNoticeState
    @Environment(\.locale) private var locale

    var body: some View {
        let time = state.relativeTime(locale: locale)
        Label("\(state.name) \(time)", systemImage: state.icon)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .modifier(LiveSoundBackground(isNew: state.isNew, shape: Capsule()))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(state.name), \(time)"))
            .allowsHitTesting(false)
    }
}

struct LiveSoundPanel: View {
    let state: SoundNoticeState
    @Environment(\.locale) private var locale

    var body: some View {
        let time = state.relativeTime(locale: locale)
        VStack(spacing: 8) {
            Image(systemName: state.icon).font(.largeTitle)
            Text(state.name).font(.title.weight(.bold))
            Text(time).font(.title3)
        }
        .padding(state.isNew ? 16 : 0)
        .frame(maxWidth: state.isNew ? .infinity : nil)
        .background {
            if state.isNew {
                RoundedRectangle(cornerRadius: 16).fill(Color.mioAccent)
                    .environment(\.colorScheme, .light)
            }
        }
        .foregroundStyle(state.isNew ? .white : Color.mioTextPrimary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(state.name), \(time)"))
    }
}

private struct LiveSoundBackground<Surface: InsettableShape>: ViewModifier {
    let isNew: Bool
    let shape: Surface

    func body(content: Content) -> some View {
        if isNew {
            content.background {
                shape.fill(Color.mioAccent).environment(\.colorScheme, .light)
            }
        } else {
            content.modifier(LiveSurface(shape: shape))
        }
    }
}
