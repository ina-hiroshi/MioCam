import SwiftUI
import UserNotifications

struct RecordsView: View {
    @ObservedObject var viewModel: MonitorViewModel
    let cameraNames: [String: String]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var showNotificationSettings = false
    @State private var isUpdatingAlerts = false
    @State private var isLoading = true

    var body: some View {
        RecordsList(
            records: viewModel.records,
            cameraNames: cameraNames,
            hasMore: viewModel.hasMoreRecords,
            onLoadMore: { Task { await load(more: true) } },
            isLoading: isLoading,
            loadFailed: viewModel.errorMessage != nil,
            onRetry: { Task { await load(more: !viewModel.records.isEmpty) } }
        )
        .navigationTitle(String(localized: "records_title", table: "Monitor"))
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(String(localized: "done")) { dismiss() }
                    .frame(minWidth: 44, minHeight: 44)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                RecordNotificationsToggle(isOn: Binding(
                    get: { viewModel.soundAlertsEnabled },
                    set: { enabled in Task { await updateAlerts(enabled) } }
                ))
                .disabled(isUpdatingAlerts)
            }
        }
        .tint(.mioTextPrimary)
        .task { await load(more: false) }
        .task(id: scenePhase) {
            guard scenePhase == .active, viewModel.soundAlertsEnabled else { return }
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            showNotificationSettings = settings.authorizationStatus == .denied
        }
        .alert(String(localized: "notification_permission", table: "Monitor"), isPresented: $showNotificationSettings) {
            Button(String(localized: "open_settings", table: "Monitor")) {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            Button(String(localized: "cancel"), role: .cancel) {}
        }
    }

    private func load(more: Bool) async {
        guard !more || !isLoading else { return }
        isLoading = true
        viewModel.errorMessage = nil
        defer { isLoading = false }
        if more {
            await viewModel.loadMoreRecords()
        } else {
            await viewModel.loadRecords()
        }
    }

    private func updateAlerts(_ enabled: Bool) async {
        guard !isUpdatingAlerts else { return }
        isUpdatingAlerts = true
        defer { isUpdatingAlerts = false }
        if enabled {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                guard (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) == true else {
                    showNotificationSettings = true
                    return
                }
            } else if settings.authorizationStatus == .denied {
                showNotificationSettings = true
                return
            }
        }
        await viewModel.setSoundAlerts(enabled)
    }
}

struct RecordNotificationsToggle: View {
    @Binding var isOn: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private var status: String {
        isOn
            ? String(localized: "notifications_on", table: "Monitor")
            : String(localized: "notifications_off", table: "Monitor")
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    Label(status, systemImage: isOn ? "bell" : "bell.slash")
                        .fixedSize()
                }
                Image(systemName: isOn ? "bell" : "bell.slash")
            }
            .font(.subheadline.weight(.semibold))
        }
        .toggleStyle(.button)
        .tint(.mioTextPrimary)
        .frame(minWidth: 44, minHeight: 44)
        .accessibilityLabel(String(localized: "notifications", table: "Monitor"))
        .accessibilityValue(status)
    }
}

struct RecordsList: View {
    let records: [CareEvent]
    let cameraNames: [String: String]
    let hasMore: Bool
    let onLoadMore: () -> Void
    var isLoading = false
    var loadFailed = false
    var onRetry: () -> Void = {}
    var referenceDate: Date = Date()

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var filter = Filter.all

    private enum Filter: CaseIterable, Hashable {
        case all, cry, pet

        var title: String {
            switch self {
            case .all: String(localized: "filter_all", table: "Monitor")
            case .cry: CareSoundKind.cry.monitorName
            case .pet: CareSoundKind.bark.monitorName
            }
        }

        func includes(_ kind: CareSoundKind) -> Bool {
            switch self {
            case .all: true
            case .cry: kind == .cry
            case .pet: kind.isPet
            }
        }
    }

    private struct EventRow: Identifiable {
        struct ID: Hashable {
            let cameraID: String
            let eventID: String
        }

        let event: CareEvent
        var id: ID { ID(cameraID: event.cameraId, eventID: event.id) }
    }

    private var days: [Date: [CareEvent]] {
        Dictionary(grouping: records.filter { filter.includes($0.kind) }) {
            Calendar.current.startOfDay(for: $0.occurredAt)
        }
    }

    var body: some View {
        let grouped = days
        List {
            Section {
                if dynamicTypeSize.isAccessibilitySize {
                    ForEach(Filter.allCases, id: \.self) { option in
                        Button {
                            filter = option
                        } label: {
                            Label(option.title, systemImage: filter == option ? "checkmark.circle.fill" : "circle")
                                .frame(minHeight: 44)
                        }
                        .accessibilityAddTraits(filter == option ? .isSelected : [])
                    }
                } else {
                    Picker(String(localized: "record_filter", table: "Monitor"), selection: $filter) {
                        ForEach(Filter.allCases, id: \.self) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(minHeight: 44)
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets())

            ForEach(grouped.keys.sorted(by: >), id: \.self) { day in
                let events = (grouped[day] ?? []).sorted { $0.occurredAt > $1.occurredAt }
                Section {
                    ForEach(events.map { EventRow(event: $0) }) { row in
                        eventRow(row.event)
                    }
                    .listRowBackground(Color.mioSecondaryBg)
                } header: {
                    Text(dayTitle(day))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.mioTextSecondary)
                        .textCase(nil)
                }
            }

            Section {
                if isLoading {
                    ProgressView(String(localized: "loading"))
                } else if loadFailed {
                    Text(String(localized: "records_failed", table: "Monitor"))
                    Button(String(localized: "retry", table: "Monitor"), action: onRetry)
                        .frame(minHeight: 44)
                } else {
                    if grouped.isEmpty {
                        Text(String(localized: "records_empty", table: "Monitor"))
                    }
                    if hasMore {
                        Button(String(localized: "load_more", table: "Monitor"), action: onLoadMore)
                            .frame(minHeight: 44)
                    }
                }
            } footer: {
                Text(String(localized: "records_privacy", table: "Monitor"))
                    .foregroundStyle(Color.mioTextSecondary)
            }
            .listRowBackground(Color.mioSecondaryBg)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.mioPrimary.ignoresSafeArea())
        .foregroundStyle(Color.mioTextPrimary)
        .tint(.mioTextPrimary)
    }

    private func eventRow(_ event: CareEvent) -> some View {
        let titleLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))
        return HStack(spacing: 10) {
            Image(systemName: event.kind.isPet ? "pawprint" : "drop")
                .font(.title3)
                .foregroundStyle(event.kind.isPet ? Color.mioAccentSub : Color.mioAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                titleLayout {
                    Text(event.kind.monitorName)
                        .accessibilitySortPriority(2)
                    Text(event.occurredAt, style: .time)
                        .monospacedDigit()
                }
                .font(.body.weight(.semibold))
                if let name = cameraNames[event.cameraId] {
                    Text(name)
                        .font(.footnote)
                        .foregroundStyle(Color.mioTextSecondary)
                        .accessibilitySortPriority(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .frame(minHeight: 50)
        .accessibilityElement(children: .combine)
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(day, inSameDayAs: referenceDate) {
            return String(localized: "today", table: "Monitor")
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: referenceDate),
           calendar.isDate(day, inSameDayAs: yesterday) {
            return String(localized: "yesterday", table: "Monitor")
        }
        return day.formatted(date: .abbreviated, time: .omitted)
    }
}

extension CareSoundKind {
    var monitorName: String {
        isPet ? String(localized: "sound_pet", table: "Monitor") : String(localized: "sound_cry", table: "Monitor")
    }
}
